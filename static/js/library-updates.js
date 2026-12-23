/* Une vérification légère pour toutes les sections. Les lecteurs restent montés. */
(function () {
  "use strict";
  let timer=0,busy=false,applying=false,account="",known=null,pending=new Set(),delay=3000;
  const visible=()=>!document.hidden&&typeof Auth!=="undefined"&&!!Auth.user;
  const has=(set,...domains)=>domains.some(domain=>set.has(domain));
  async function apply() {
    if(window.CvLiveDom&&!CvLiveDom.active)return CvLiveDom.background(apply);
    if(applying||!pending.size||!visible()||typeof App==="undefined")return;
    // Un champ en cours de saisie garde son DOM ; les données sont appliquées à sa sortie.
    if(document.activeElement?.matches("input,textarea,[contenteditable=true]"))return;
    applying=true;
    const changed=pending;pending=new Set();
    const view=App.view,node=document.getElementById("view-"+view),scroll=node?.scrollTop||0;
    const playlistKeepsScroll=view==='music'&&window.Music?._personalPlaylist?.page===window.Music?._curThunk;
    try {
      const tasks=[];
      // « Ma liste » seule : drapeaux corrigés sur place (syncFavorites). Recharger tout le
      // catalogue redessinait la grille et renvoyait la page vers le haut.
      let favReload=false;
      if(changed.has("favorites")&&!has(changed,"movies","series")){
        try{await syncFavorites();}catch(_){favReload=true;}
      }
      if(has(changed,"movies")||favReload||(changed.has("favorites")&&has(changed,"series")))tasks.push(loadMovies({background:true}));
      if(has(changed,"series")||favReload||(changed.has("favorites")&&has(changed,"movies")))tasks.push(loadSeries({background:true}));
      const results=await Promise.allSettled(tasks);
      if(results.some(result=>result.status==="rejected"))throw new Error("Actualisation différée");
      if(has(changed,"music"))window.CvMusicLibraryCrates?.invalidate();
      if(has(changed,"movies","series","favorites")){
        App._homeStale=true;
        if(App.view==="home"){await loadHome({background:true});if(!App.homeData)throw new Error("Accueil non actualisé");App._homeStale=false;}
      }
      if(App.view==="favorites"&&has(changed,"movies","series","favorites","progress"))await _refreshFavoritesFromServer();
      if(has(changed,"progress","movies","series")){
        if(typeof buildInProgressRow==="function"){
          if(App.view==="home")buildInProgressRow(document.getElementById("home-rows"),null,true);
          else if(["movies","series"].includes(App.view))buildInProgressRow(document.getElementById(App.view+"-in-progress"),App.view==="movies"?"movie":"episode");
        }
      }
      if(has(changed,"series","progress")&&typeof _cvRefreshSeriesCatalog==="function")await _cvRefreshSeriesCatalog();
      if(App.view==="music"&&has(changed,"music")){
        const music=window.Music;
        if(music?._libraryCrates)await music._libraryCrates.refresh();
        else if(!await music?._refreshLibraryView?.()&&music?._curThunk){const navigating=window._navApplying;window._navApplying=true;try{await music._curThunk();}finally{window._navApplying=navigating;}}
        music?._refreshStatus?.();
      }
      if(has(changed,"clips"))await window.Clips?.reload();
      if(App.view==="youtube"&&has(changed,"youtube"))await loadYoutube();
      if(has(changed,"music","clips"))_refreshMusicCount();
      if(App.view==="sagas"&&has(changed,"movies","series")){
        if(typeof _uvCache!=="undefined")_uvCache.clear();
        const dossier=node?.querySelector(".uv-universe");
        if(typeof _uvListTs!=="undefined")_uvListTs=0;
        if(dossier&&typeof _uvCur!=="undefined"&&_uvCur)await openUniverse(_uvCur.id,_uvCur.order,true);
        else if(typeof initSagasPage==="function")initSagasPage();
      }
      if(typeof searchOverlay!=="undefined"&&!searchOverlay.classList.contains("hidden")&&typeof _soRender==="function")_soRender();
      document.dispatchEvent(new CustomEvent("cv:library-change",{detail:{domains:[...changed]}}));
    } catch (_) {changed.forEach(domain=>pending.add(domain));}
    finally {
      if(App.view===view&&node&&!playlistKeepsScroll)node.scrollTop=scroll;
      applying=false;
    }
  }
  // Ajout / retrait dans Ma liste (ici ou sur un autre appareil) : seuls les drapeaux
  // `favorite` changent. On les aligne sur le serveur et on repeint les boutons des
  // cartes déjà affichées, sans redessiner la grille ni toucher au défilement.
  async function syncFavorites() {
    if(typeof API.favorites!=="function")throw new Error("Ma liste indisponible");
    const r=await API.favorites();
    if(!r||typeof r!=="object"||!Array.isArray(r.movies))throw new Error("Ma liste indisponible");
    const paths=new Set(r.movies.map(m=>m&&m.file_path).filter(Boolean));
    const shows=new Set((r.shows||[]).map(s=>s&&s.show_key).filter(Boolean));
    const paint=(attr,value,on)=>{
      try{document.querySelectorAll(`.cv-card[${attr}="${CSS.escape(value)}"] [data-act="list"]`).forEach(b=>b.setAttribute("aria-pressed",on?"true":"false"));}catch(_){}
    };
    for(const m of App.movies||[]){
      if(!m||!m.file_path)continue;
      const on=paths.has(m.file_path);
      if(!!m.favorite===on)continue;
      m.favorite=on;
      if(typeof _catGridState==="function")_catGridState(m.file_path);
      paint("data-fp",m.file_path,on);
    }
    for(const s of App.series||[]){
      if(!s||!s.show_key)continue;
      const on=shows.has(s.show_key);
      if(!!s.favorite===on)continue;
      s.favorite=on;
      if(typeof _catGridStateShow==="function")_catGridStateShow(s.show_key);
      paint("data-show-key",s.show_key,on);
    }
  }
  async function check() {
    clearTimeout(timer);
    if(busy)return;
    if(!visible()){timer=setTimeout(check,3000);return;}
    busy=true;
    try {
      const user=String(Auth.user.id||Auth.user.username);
      if(account!==user){account=user;known=null;pending.clear();}
      const result=await API.get("/api/library/changes"),next=result.revisions||{};
      if(known)for(const domain of new Set([...Object.keys(known),...Object.keys(next)]))if(known[domain]!==next[domain])pending.add(domain);
      known=next;delay=3000;if(window.CvLiveDom)await CvLiveDom.background(apply);else await apply();
    } catch (_) {delay=15000;}
    finally {busy=false;timer=setTimeout(check,delay);}
  }
  document.addEventListener("visibilitychange",()=>{if(!document.hidden)check();});
  document.addEventListener("focusout",()=>{if(pending.size)setTimeout(apply,0);});
  window.addEventListener("focus",check);
  window.CvLibraryUpdates={check,flush:apply};
  timer=setTimeout(check,1500);
})();
