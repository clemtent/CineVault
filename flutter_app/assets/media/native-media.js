/* Adaptation des composants originaux : historique local, gestes et commandes natives. */
(() => {
  'use strict';
  const B=CvNativeBridge,M=Music,$=id=>document.getElementById(id),content=$('music-content'),music=$('view-music'),sagas=$('sagas-root');
  let config={},route='',dead=false,visible=true,stack=[],frames=0,player={playing:false},albumKey='',playlistId='',autoTracks=[];
  const originals={album:M._openAlbum,playlist:M._openPlaylist,artist:M._openArtist,auto:M._renderAutoPlaylist,show:M._show};
  const send=B.send;
  const listPlaylists=API.plList.bind(API),getPlaylist=API.plGet.bind(API),createPlaylist=API.plCreate.bind(API);
  API.plList=kind=>listPlaylists(config.data?.playlistKind||kind);
  API.plCreate=(name,kind)=>createPlaylist(name,config.data?.playlistKind||kind);
  API.plGet=async id=>{const value=await getPlaylist(id);if(config.data?.playlistKind!=='video')return value;const result={...value,kind:'video',items:(value.items||[]).map(t=>({...t,kind:'clip'}))};B.remember(result);return result;};
  M.audio={get paused(){return !player.playing;},get duration(){return 0;},get currentTime(){return 0;},pause(){send('pause');}};
  M.inited=true;M.loaded=true;
  M._wire=()=>{};M._sync=()=>{};M._toast=message=>send('toast',{message:String(message)});
  M.play=(rows,index=0)=>send('play',{tracks:(rows||[]).map(B.cleanTrack),index,shuffle:M.shuffle});
  M._ctxQueue=rows=>send('queue',{tracks:(rows||[]).map(B.cleanTrack)});
  M._toggleShuffle=()=>{M.shuffle=!M.shuffle;};
  M._playPlaylistItems=p=>send('play',{tracks:(p?.items||[]).map(B.cleanTrack),index:0,title:p?.name||''});
  M._ctxPlayTrack=t=>M.play([B.tracks.get(String(t.id))||t],0);
  M._navInto=thunk=>{M._libraryCrates?.destroy();M._libraryCrates=null;M._collectionObserver?.disconnect();M._catIO?.disconnect();music.classList.add('music-detail-open');if(!window._navApplying&&M._curThunk)stack.push(M._curThunk);M._curThunk=thunk;notifyHistory();};
  M._collectionBack=()=>api.back();window.navBack=()=>api.back();window._navStack=stack;
  M._show=(tab,force)=>{if(M._curThunk&&!window._navApplying&&tab&&tab!==M.tab){stack.push(M._curThunk);notifyHistory();}albumKey='';playlistId='';autoTracks=[];content._cvLiveRefresh=null;return originals.show(tab,force);};
  M._openAlbum=(key,a,autoplay=false)=>{albumKey=key;playlistId='';music.scrollTop=0;return originals.album(key,a||B.albums.get(key),autoplay);};
  M._openPlaylist=id=>{playlistId=String(id);albumKey='';music.scrollTop=0;return originals.playlist(id);};
  M._openArtist=name=>{albumKey='';playlistId='';music.scrollTop=0;return originals.artist(name);};
  M._renderAutoPlaylist=(c,meta,tracks)=>{autoTracks=tracks;return originals.auto(c,meta,tracks);};
  M.openFull=()=>send('openPlayer');
  window.PlaylistPicker={open:(id,kind)=>send('addPlaylist',{id:String(id),kind:kind||'music'})};
  window.Player={playClips:(rows,index,title)=>send('play',{tracks:rows.map(row=>B.cleanTrack({...row,kind:'clip'})),index,title})};
  window.setView=()=>{};window._hdrDdSyncMusic=()=>{};
  function notifyHistory(){send('history',{canGoBack:stack.length>0});}
  function cleanup(){M._libraryCrates?.destroy();M._libraryCrates=null;M._physicalDirectoryWatch?.();M._collectionObserver?.disconnect();M._catIO?.disconnect();M._dropRecordShelves?.(content);CvSagaDossier?.leave();}
  function currentRows(){if(albumKey)return [...content.querySelectorAll('.mtrack[data-id]')].map(n=>B.tracks.get(n.dataset.id)).filter(Boolean);if(playlistId)return B.playlists.get(playlistId)?.items||[];return autoTracks||[];}
  function tools(){frames=0;if(dead)return;const header=content.querySelector('.malbum-head-info,.pl-hero2-info,.art-hero-info');if(header&&!header.querySelector('.native-collection-actions')){const bar=document.createElement('div');bar.className='native-collection-actions';bar.innerHTML='<button class="cv-btn cv-btn--ghost cv-btn--sm" data-native-back aria-label="Retour">← Retour</button><button class="cv-btn cv-btn--secondary cv-btn--sm" data-native-download>Télécharger</button>'+(playlistId?'<button class="cv-btn cv-btn--ghost cv-btn--sm" data-native-playlist-options>Options de la playlist</button>':'');header.append(bar);}
    if(content.querySelector('.music-collection-back'))header?.querySelector('[data-native-back]')?.remove();
    if(config.data?.playlistKind==='video')header?.querySelector('[data-native-download]')?.remove();
    const hint=content.querySelector('.pl-head .home-shelf-sub');if(hint?.textContent.includes('clic droit'))hint.textContent=hint.textContent.replace('clic droit sur un titre', 'menu ⋯ d’un titre');
    for(const row of content.querySelectorAll('.mtrack,.plrow,.cat-r,.cat-c')){if(row.querySelector('.native-track-more'))continue;const id=row.dataset.id||B.playlists.get(playlistId)?.items?.[+row.dataset.i]?.id;if(!id)continue;const button=document.createElement('button');button.className='native-track-more';button.type='button';button.setAttribute('aria-label','Options du titre');button.textContent='⋯';button.dataset.nativeTrack=id;const slot=row.querySelector('.plrow-tools,.mtrack-add,.cat-add');if(slot?.matches('.plrow-tools'))slot.append(button);else if(slot)slot.replaceWith(button);else row.append(button);}
    for(const img of document.querySelectorAll('img[src^="/static/"]'))img.src=API.withTk(img.getAttribute('src'));
    if(config.kind==='disc')CvPhysicalEditions.syncTray(content.querySelector('.mlc-tray'));
  }
  const observer=new MutationObserver(()=>{if(!frames)frames=requestAnimationFrame(tools);});observer.observe(content,{childList:true,subtree:true});
  function renderDossier(d){cleanup();music.hidden=true;sagas.hidden=false;sagas.className='cv-saga-collection';const entries=d.entries||[],groups=[];for(const e of entries){const name=String(e.label||'').split(' · ')[0];let group=groups.at(-1);if(!group||group.name!==name){group={name,items:[]};groups.push(group);}group.items.push(e);}
    sagas.innerHTML='<div class="uv-universe"><button class="cv-btn cv-btn--ghost" data-uv-back>← Retour aux sagas</button><div class="uv-controls">'+(d.orders||['release']).map(order=>'<button class="cv-btn cv-btn--secondary" data-native-order="'+B.esc(order)+'" aria-pressed="'+(order===d.order)+'">'+({release:'Ordre de sortie',chronological:'Chronologique'}[order]||B.esc(order))+'</button>').join('')+'</div><div class="uv-body">'+groups.map(g=>'<section class="uv-group">'+(g.name?'<h2 class="uv-group__title">'+B.esc(g.name)+'</h2>':'')+'<div class="uv-entries" role="list">'+g.items.map(_uvEntryHtml).join('')+'</div></section>').join('')+'</div></div>';
    CvSagaCollection.mountUniverse(sagas,d);sagas.querySelector('[data-uv-back]')?.addEventListener('click',()=>send('back'));if(config.data?.focusTmdbId){const e=entries.find(e=>+e.tmdb_id===+config.data.focusTmdbId);sagas.querySelector('[data-dossier-pos="'+e?.position+'"]')?.click();}
  }
  function disc(t){cleanup();music.hidden=false;sagas.hidden=true;document.body.classList.add('native-disc');music.classList.add('music-detail-open');const key=t.album_key||t.albumKey||'current',id=t.has_cover?t.id:t.cover_id||t.id;
    const art='<img class="mcov" src="'+B.esc(API.musicCoverUrl(id))+'" alt="Pochette de '+B.esc(t.album||t.title)+'">';
    content.innerHTML='<div class="mlc-library"><div class="mlc-tray native-playing-shelf"><div class="mlc-browser-stage"><span class="mlc-wood-shelf" aria-hidden="true"></span><button type="button" class="mlc-browser-album" data-offset="0" data-selected="true" style="--mlc-offset:0" data-cv-album="'+B.esc(key)+'" data-cv-track="'+B.esc(id)+'" aria-label="Voir le disque"><span class="mlc-vinyl-record"><span class="mlc-vinyl-label">'+art+'</span><span class="mlc-vinyl-hole"></span></span><span class="mlc-vinyl-inner"></span><span class="mlc-vinyl-jacket"><span class="mlc-browser-cover">'+art+'</span><span class="mlc-vinyl-spine"></span><span class="mlc-vinyl-edge"></span><span class="mlc-vinyl-back"></span></span></button></div><div class="mlc-browser-actions"></div></div></div>';
    if(t.physical)CvVinylAppearance.rememberAlbums([{key,cover_id:id,physical:t.physical}]);CvVinylAppearance.refresh();}
  const api={
    configure(value){if(dead)return;B.configure(value);config=value;document.documentElement.classList.toggle('cv-reduce-motion',!!value.reduced);document.documentElement.style.setProperty('--native-bottom',(+value.bottomInset||0)+'px');document.documentElement.style.setProperty('--native-text-scale',+value.textScale||1);document.body.dataset.kind=value.kind;
      const scale=Math.min(1.6,Math.max(.8,+value.textScale||1));for(const [key,size]of Object.entries({display:32,headline:26,'title-lg':18,title:16,body:15,'body-sm':13,label:14,caption:12,overline:11,badge:11,tab:11}))document.documentElement.style.setProperty('--cv-fs-'+key,`calc(${size*scale} * var(--cv-dp))`);
      const next=String(value.account||'')+'|'+value.kind+'|'+JSON.stringify(value.data?.route||value.data?.page||value.data?.universe||value.data?.track?.id||value.data?.universes||'');if(next===route)return;route=next;cleanup();stack.length=0;notifyHistory();document.body.classList.remove('native-disc');content.replaceChildren();sagas.replaceChildren();albumKey='';playlistId='';autoTracks=[];content._cvLiveRefresh=null;
      if(value.kind==='dossier'){renderDossier(value.data.universe);if(value.data.soundtrack)CvSagaSoundtracks.open(value.data.universe);return;}
      if(value.kind==='sagas'){music.hidden=true;sagas.hidden=false;sagas.className='cv-saga-collection '+(value.data.grid?'native-sagas-grid':'native-sagas');const rows=value.data.universes||[];sagas.innerHTML='<div class="uv-grid" role="list">'+rows.map(CvSagaCollection.card).join('')+'</div>';CvSagaCollection.mountList(sagas,rows);return;}
      music.hidden=false;sagas.hidden=true;music.scrollTop=0;M._curThunk=null;
      if(value.kind==='disc'){disc(value.data.track||{});return;}
      const p=value.data||{},page=p.page||'home';M.tab=page;music.dataset.musicTab=page;
      if(page==='album')M._openAlbum(p.album?.key,p.album,false);else if(page==='artist')M._openArtist(p.title);else if(page==='playlist')M._openPlaylist(p.id);else if(page==='chart')M._openChart(p.key);else if(page==='liked'){M._curThunk=()=>{};API.get('/api/music/liked').then(rows=>M._renderAutoPlaylist(content,{title:'Titres likés',kicker:'TES COUPS DE CŒUR',style:'immersive'},rows));}else M._show(page,true);
      stack.length=0;notifyHistory();
    },
    resolve:B.resolve,
    back(){if(stack.length){cleanup();const thunk=stack.pop();window._navApplying=true;try{thunk();}finally{window._navApplying=false;}notifyHistory();music.scrollTop=0;}else send('back');},
    refresh(){if(dead||!visible)return;if(content._cvLiveRefresh)Promise.resolve(content._cvLiveRefresh()).catch(()=>{});else if(M._libraryCrates)M._libraryCrates.refresh();else if(M._curThunk){const y=music.scrollTop;window._navApplying=true;try{M._curThunk();}finally{window._navApplying=false;}requestAnimationFrame(()=>{music.scrollTop=y;});}},
    player(value){player=value||{};M.track=value.track;M.shuffle=!!value.shuffle;M.repeat=+value.repeat||0;M._highlightRow();document.body.dataset.playing=String(!!value.playing);},
    visible(value){visible=!!value;document.body.dataset.visible=String(visible);if(!visible){M._closeCtx();window.MusicInsights?.close();CvVinylAppearance.release(document);}else CvVinylAppearance.observe(document);},
    getState(){return {kind:config.kind,route,history:stack.length,audioElements:document.querySelectorAll('audio,video').length,renderedAlbums:content.querySelectorAll('.malbum').length,crates:content.querySelectorAll('.mlc-crate').length,dvd:sagas.querySelectorAll('.uv-dvd__case').length};},
    destroy(){if(dead)return;dead=true;cleanup();observer.disconnect();cancelAnimationFrame(frames);clearInterval(M._chartRefreshTimer);CvVinylAppearance.release(document);B.destroy();}
  };
  window.CvSagaSoundtracks={mountList(root){if(root._nativeScoreBound)return;root._nativeScoreBound=true;root.addEventListener('click',event=>{const button=event.target.closest('[data-uv-music]');if(!button)return;event.preventDefault();event.stopPropagation();send('soundtrack',{id:button.dataset.uvMusic});});},enter(){},open:async d=>{const title=sagas.querySelector('#uv-dossier-selected-title')?.textContent||d.name;stack.push(()=>renderDossier(d));music.hidden=false;sagas.hidden=true;M._curThunk=()=>{};const result=await API.musicSearch(title);M._renderAutoPlaylist(content,{title:'Bandes originales · '+title,kicker:'SUR TON SERVEUR',style:'immersive'},result.tracks||[]);notifyHistory();}};
  document.addEventListener('click',event=>{const action=event.target.closest('[data-native-back],[data-native-download],[data-native-playlist-options],[data-native-track],[data-native-order]');if(action){event.preventDefault();event.stopPropagation();if(action.hasAttribute('data-native-back'))api.back();else if(action.hasAttribute('data-native-download'))send('download',{tracks:currentRows().map(B.cleanTrack),title:content.querySelector('h1')?.textContent||''});else if(action.hasAttribute('data-native-playlist-options'))send('playlistOptions',{id:playlistId,kind:config.data?.playlistKind||'music'});else if(action.dataset.nativeTrack)send('trackMenu',{track:B.tracks.get(action.dataset.nativeTrack)||{id:action.dataset.nativeTrack}});else if(action.dataset.nativeOrder)send('order',{order:action.dataset.nativeOrder});return;}
    const link=event.target.closest('a');if(link){const href=link.getAttribute('href')||'';if(href.startsWith('#/saga/')){event.preventDefault();send('saga',{id:decodeURIComponent(href.slice(7))});}else if(href.startsWith('/static/')){event.preventDefault();}else if(link.closest('.cv-edition-gallery')){event.preventDefault();send('openLink',{url:href});}}
  },true);
  document.addEventListener('keydown',event=>{if(event.target.matches('input,textarea,select'))return;if(event.key==='Escape'){event.preventDefault();api.back();}else if(['Enter',' '].includes(event.key)&&event.target.hasAttribute('data-cvs-key')){event.preventDefault();event.target.click();}});
  document.addEventListener('contextmenu',event=>{const row=event.target.closest('[data-id]');if(row&&B.tracks.has(row.dataset.id)){event.preventDefault();send('trackMenu',{track:B.tracks.get(row.dataset.id)});}});
  document.addEventListener('click',event=>{if(config.kind==='disc'&&innerHeight<=230&&event.target.closest('.mlc-browser-album[data-cv-media="cd"]'))content.querySelector('.cv-cd-toggle')?.click();});
  let swipe;
  document.addEventListener('pointerdown',event=>{if(config.kind==='disc'&&event.isPrimary&&!event.target.closest('.mlc-browser-actions button'))swipe={x:event.clientX,y:event.clientY,at:performance.now()};},{passive:true});
  document.addEventListener('pointerup',event=>{if(!swipe)return;const dx=event.clientX-swipe.x,dy=event.clientY-swipe.y,elapsed=performance.now()-swipe.at;swipe=null;if(elapsed<1500&&Math.abs(dx)>Math.max(38,innerWidth*.13)&&Math.abs(dx)>Math.abs(dy)*1.4)send(dx<0?'trackNext':'trackPrevious');},{passive:true});
  document.addEventListener('pointercancel',()=>{swipe=null;},{passive:true});
  addEventListener('pagehide',()=>api.destroy(),{once:true});window.CvNativeMedia=Object.freeze(api);send('ready');
})();
