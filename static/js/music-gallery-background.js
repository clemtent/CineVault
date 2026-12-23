/* Galerie de fond : images déjà présentes, aucun appel catalogue ni boucle JS. */
(() => {
  'use strict';
  const view=document.getElementById('view-music'),content=document.getElementById('music-content');
  if(!view||!content||!view.parentElement)return;
  const tabs = new Set(['home','artists','songs','albums','playlists']);
  const background = document.createElement('div');
  background.className = 'cv-music-gallery-bg';
  background.hidden = true;
  background.setAttribute('aria-hidden','true');
  view.before(background);
  const fullscreen = document.getElementById('fs-modal');
  const login = document.getElementById('auth-overlay');
  let timer = null, scrollTimer = null, signature = '', account = '', visibleTab = '';
  function safe(value) {
    if (!value) return '';
    try {
      const url = new URL(value, location.href);
      return url.origin === location.origin && url.pathname.startsWith('/api/') ? url.href : '';
    } catch (_) { return ''; }
  }
  const tabName = () => view.dataset.musicTab || 'home';
  const isActive = tab => view.classList.contains('active') && !view.classList.contains('music-detail-open') &&
    !fullscreen?.classList.contains('open') && !(login && !login.classList.contains('hidden')) &&
    !document.body.classList.contains('cv-modal-open') && !document.hidden && tabs.has(tab);
  function pick(items, getImages, limit) {
    const seen = new Set(), tiles = [];
    for (const item of items) {
      const tile = [...new Set(getImages(item).map(safe).filter(Boolean))].slice(0, 4);
      const key = tile.join('|');
      if (!key || seen.has(key)) continue;
      seen.add(key);
      tiles.push(tile);
      if (tiles.length === limit) break;
    }
    return tiles;
  }
  const imageURL = img => img.currentSrc || img.getAttribute('src');
  function refresh(){
    timer=null;const tab=tabName(),owner=String(typeof Auth!=='undefined'?Auth.user?.id||'':''),api=typeof API!=='undefined'?API:window.API;
    if(owner!==account){signature='';background.replaceChildren();account=owner;}
    if(!isActive(tab)){background.hidden=true;return;}
    background.dataset.motion=window.CvMusicPiPPreference?.shouldReduceLyrics?.(matchMedia('(prefers-reduced-motion: reduce)').matches,document.documentElement.classList.contains('cv-reduce-motion')||document.body.classList.contains('no-animations'))?'reduced':'full';
    background.dataset.musicMotion=background.dataset.motion;
    let tiles=[];
    const limit = tab === 'playlists' ? 6 : 12;
    if(tab==='home')tiles=pick(window.Music?._home?.most_played||[],t=>[api?.musicCoverUrl?.(t.has_cover?t.id:t.cover_id||t.id)],limit);
    if(tab==='artists')tiles=pick(content.querySelectorAll('.mlc-crate-caption strong'),n=>[api?.musicArtistImg?.(n.textContent)],limit);
    if(tab==='playlists')tiles=pick(content.querySelectorAll('.plgrid .plhome'),card=>Array.from(card.querySelectorAll('img')).slice(0,4).map(imageURL),limit);
    const selectors={home:'#sec-most img',artists:'.martist-circle img,.mlc-crate img',songs:'.mtrack-cov img,.cat-r-cov img,.cat-c-cov img',albums:'.malbum-cover img.mcov',playlists:'.plgrid img'};
    if(!tiles.length)tiles=pick(content.querySelectorAll(selectors[tab]),img=>[imageURL(img)],limit);
    if(!tiles.length){background.hidden=true;return;}
    const next=tab+'|'+JSON.stringify(tiles);
    if(signature===next){background.hidden=false;return;}
    signature=next;background.dataset.kind=tab;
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
    background.hidden=false;
  }
  function schedule(){if(timer===null&&scrollTimer===null&&isActive(tabName()))timer=setTimeout(refresh,180);}
  function viewChanged() {
    const tab = tabName(), next = isActive(tab) ? tab : '';
    if (visibleTab === next) return;
    visibleTab = next;
    if (!next || background.dataset.kind !== tab) background.hidden = true;
    if (!next) { clearTimeout(timer); timer = null; }
    else schedule();
  }
  view.addEventListener('scroll', () => {
    if (background.hidden || background.dataset.motion === 'reduced') return;
    if (scrollTimer === null) background.setAttribute('data-scrolling','');
    clearTimeout(scrollTimer);
    scrollTimer = setTimeout(() => {
      scrollTimer = null;
      background.removeAttribute('data-scrolling');
      schedule();
    }, 180);
    clearTimeout(timer); timer = null;
  }, {passive:true});
  new MutationObserver(schedule).observe(content,{childList:true,subtree:true});
  const visibility = new MutationObserver(viewChanged);
  visibility.observe(view,{attributes:true,attributeFilter:['class','data-music-tab']});
  for (const surface of [document.body, fullscreen, login]) if (surface) visibility.observe(surface,{attributes:true,attributeFilter:['class']});
  document.addEventListener('visibilitychange',viewChanged);
  document.addEventListener('cv:auth-changed',() => { background.hidden=true; schedule(); });
  document.addEventListener('cv:music-pip-preference-change',schedule);
  window.addEventListener('cv:music-pip-preference-change',schedule);
  window.CvMusicGalleryBackground=Object.freeze({refresh:schedule});viewChanged();
})();
