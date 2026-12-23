/* Bibliothèque réelle par artiste : données complètes en mémoire, DOM paginé et borné. */
(function () {
  "use strict";
  const CRATE_PAGE = 24, ALBUM_PAGE = 36, PREVIEWS = 4, BROWSER_RADIUS = 3, CACHE_TTL = 300000;
  const collator = new Intl.Collator("fr", {numeric:true,sensitivity:"base"});
  const escape = value => String(value ?? "").replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
  const fold = value => String(value ?? "").normalize("NFKD").replace(/[\u0300-\u036f]/g,"").toLocaleLowerCase("fr").trim();
  // Les noms bilingues partagent leur écriture latine ; aucun rapprochement flou.
  const artistKey = value => {
    let name=fold(value);
    if(/[a-z]{2}/.test(name)&&/[^\u0000-\u024f\s\p{P}\p{S}]/u.test(name)) {
      const latin=name.replace(/[^a-z0-9\s\p{P}\p{S}]/gu,"");
      if(latin.replace(/[^a-z0-9]/g,"").length>=3)name=latin;
    }
    return name.replace(/[^\p{L}\p{N}]/gu,"") || fold(value);
  };
  const ownerOf = album => [album.album_artist,album.artist,album.primary_artist].map(value=>String(value||"").trim()).find(Boolean) || tr("Artiste inconnu");
  const letterOf = name => /^[a-z]/i.test(fold(name)) ? fold(name)[0].toUpperCase() : "#";
  const albumGenres = album => [...new Set((Array.isArray(album.genres) ? album.genres : String(album.genre || "").split(/[;,]/)).map(value=>String(value).trim()).filter(Boolean))];
  const yearOf = album => +(String(album.year || "").match(/\d{4}/)?.[0] || 0);
  const addedOf = album => +album.added_at || Date.parse(album.added_at) || 0;
  const formatsOf=album=>{const values=window.CvPhysicalEditions?.formats?.(album.physical)||[album.physical?.status==='found'?album.physical.media_type:'unknown'];return values.length?values:['unknown'];};
  const formatCounts=rows=>{const counts={all:rows.length,vinyl:0,cd:0,unknown:0};for(const album of rows)for(const kind of formatsOf(album))if(kind in counts)counts[kind]++;return counts;};
  const caches = new Map();
  let pickerSequence=0;
  const cloneState = state => JSON.parse(JSON.stringify(state));

  function albumsSorted(albums, sort) {
    const byTitle = (a,b) => collator.compare(a.album || "",b.album || "") || collator.compare(a.key,b.key);
    return albums.slice().sort((a,b) => {
      if (sort === "artist" || sort === "artist-desc") return (sort==="artist-desc"?-1:1)*collator.compare(ownerOf(a),ownerOf(b)) || byTitle(a,b);
      if (sort === "title-desc") return -byTitle(a,b);
      if (sort === "year-desc" || sort === "year-asc") {
        const ay=yearOf(a),by=yearOf(b);return (!ay)-(!by) || (sort==="year-asc" ? ay-by : by-ay) || byTitle(a,b);
      }
      if (sort === "added") return addedOf(b)-addedOf(a) || byTitle(a,b);
      return byTitle(a,b);
    });
  }

  function groupAlbums(rows, state={}) {
    const all = new Map(), seen = new Set(), genreNames = new Map();
    const identities=new Map(), labels=new Map(), keyAliases=new Map();
    for(const album of rows||[])for(const credit of album?.artist_credits||[]){
      if(!credit?.key||!credit.name)continue;
      const alias=artistKey(credit.name),key=String(credit.key);
      if(!identities.has(alias))identities.set(alias,key);
      const votes=labels.get(alias)||new Map();votes.set(credit.name,(votes.get(credit.name)||0)+1);labels.set(alias,votes);
    }
    for(const album of rows||[])for(const credit of album?.artist_credits||[]){if(credit?.key&&credit.name)keyAliases.set(String(credit.key),identities.get(artistKey(credit.name)));}
    const identity=name=>keyAliases.get(identities.get(artistKey(name)))||identities.get(artistKey(name))||artistKey(name);
    const preferred=name=>[...(labels.get(artistKey(name))||new Map([[name,1]]))].sort((a,b)=>b[1]-a[1]||a[0].length-b[0].length||collator.compare(a[0],b[0]))[0][0];
    for (const album of rows || []) {
      if (!album || !album.key || seen.has(String(album.key))) continue;
      if(state.format&&state.format!=="all"&&!formatsOf(album).includes(state.format))continue;
      seen.add(String(album.key));
      const names=new Map([[identity(ownerOf(album)),{name:ownerOf(album)}]]);
      if(state.includeCredits&&Array.isArray(album.artist_credits))for(const credit of album.artist_credits){const name=String(credit?.name||"").trim();if(name)names.set(identity(name),{name,creditKey:credit.key});}
      for(const [key,credit] of names){
        if(!all.has(key)){const name=preferred(credit.name);all.set(key,{key,artist:name,creditKey:credit.creditKey||identities.get(artistKey(credit.name))||"",letter:letterOf(name),aliases:new Set(),albums:[],visible:[]});}
        const group=all.get(key);group.aliases.add(credit.name);
        for(const candidate of album.artist_credits||[])if(identity(candidate.name)===key)group.aliases.add(candidate.name);
        if(identity(ownerOf(album))===key)group.aliases.add(ownerOf(album));
        group.albums.push(album);
      }
      albumGenres(album).forEach(genre=>{if(!genreNames.has(fold(genre)))genreNames.set(fold(genre),genre);});
    }
    const words=fold(state.q).split(/\s+/).filter(Boolean),selectedGenre=fold(state.genre),genres=[...genreNames.values()].sort(collator.compare);
    const result=[];
    for (const group of all.values()) {
      group.albums=albumsSorted(group.albums,state.sort);
      group.visible=group.albums.filter(album=>words.every(word=>fold([...group.aliases].join(" ")+" "+group.artist+" "+String(album.album || "")).includes(word)) && (!selectedGenre || albumGenres(album).some(genre=>fold(genre)===selectedGenre)));
      if (group.visible.length && (!state.letter || state.letter===group.letter)) result.push(group);
    }
    result.sort((a,b)=>{
      if (state.sort==="artist-desc") return -collator.compare(a.artist,b.artist);
      if (state.sort==="title" || state.sort==="title-desc") return (state.sort==="title-desc"?-1:1)*collator.compare(a.visible[0]?.album || "",b.visible[0]?.album || "") || collator.compare(a.artist,b.artist);
      if (state.sort==="year-desc" || state.sort==="year-asc") {const ay=yearOf(a.visible[0]),by=yearOf(b.visible[0]);return (!ay)-(!by) || (state.sort==="year-asc"?ay-by:by-ay) || collator.compare(a.artist,b.artist);}
      if (state.sort==="added") return addedOf(b.visible[0])-addedOf(a.visible[0]) || collator.compare(a.artist,b.artist);
      return collator.compare(a.artist,b.artist);
    });
    return {groups:result,all,genres,albums:seen.size,matched:new Set(result.flatMap(group=>group.visible.map(album=>String(album.key)))).size,letters:new Set([...all.values()].map(group=>group.letter))};
  }

  function pageSlice(items,page,size) {
    const pages=Math.max(1,Math.ceil(items.length/size)),index=Math.min(Math.max(0,+page||0),pages-1);
    return {items:items.slice(index*size,(index+1)*size),page:index,pages,total:items.length,from:items.length ? index*size+1 : 0,to:Math.min((index+1)*size,items.length)};
  }

  // Une fenêtre de sept pochettes au maximum, sans retirer d'album de la collection.
  function albumWindow(albums,index) {
    const selected=Math.min(Math.max(0,+index||0),Math.max(0,albums.length-1));
    return {index:selected,total:albums.length,items:albums.slice(Math.max(0,selected-BROWSER_RADIUS),selected+BROWSER_RADIUS+1).map((album,i)=>({album,index:Math.max(0,selected-BROWSER_RADIUS)+i,offset:Math.max(0,selected-BROWSER_RADIUS)+i-selected}))};
  }

  async function load(options) {
    const key=String(options.cacheKey || "library");let cached=caches.get(key);
    if (cached?.rows && Date.now()-cached.at<CACHE_TTL) return cached.rows;
    if (cached?.pending) return cached.pending;
    cached ||= {};caches.set(key,cached);
    cached.pending=Promise.resolve().then(options.loadAlbums).then(rows=>{
      if (!Array.isArray(rows)) throw new Error("Invalid album catalogue");
      cached.rows=rows;cached.at=Date.now();return rows;
    }).finally(()=>{cached.pending=null;});
    if(caches.size>3)caches.delete(caches.keys().next().value);
    return cached.pending;
  }

  function mount(container, options) {
    let dead=false,timer=0,closeTimer=0,resizeFrame=0,rows=[],model,buttonsAlbums=new Map(),tray=null,suppressFocus=false,lastPointer="mouse",pointerRegion=null,pointerPoint=null,hoverClosed=null;
    let hoverTimer=0,hoverKey="",motionFrame=0,motionTarget=null,motionPoint=null,drag=null,suppressClickUntil=0,picker=null,pickerFrame=0,retainedAlbumKey="";
    const state=options.state;
    const valid=()=>!dead&&container.isConnected&&(!options.isCurrent||options.isCurrent());
    const n=value=>(+value||0).toLocaleString(cvI18n.loc("fr-FR"));
    const sortOptions=[["artist",tr("Artiste · A à Z")],["artist-desc",tr("Artiste · Z à A")],["title",tr("Titre · A à Z")],["title-desc",tr("Titre · Z à A")],["year-desc",tr("Année · plus récents")],["year-asc",tr("Année · plus anciens")],["added",tr("Derniers ajouts")]];
    container.innerHTML=`<section class="mlc-library" data-view="crates" aria-busy="true"><header class="mlc-header"><h1 class="mlc-title">${tr("Artistes")}</h1><div class="mlc-tools"><label class="mlc-search"><span class="cv-sr-only">${tr("Rechercher un artiste ou un album")}</span><input type="search" placeholder="${tr("Rechercher un artiste ou un album…")}" autocomplete="off"></label><label><span class="cv-sr-only">${tr("Trier les bacs")}</span><select class="mlc-sort" aria-label="${tr("Trier les bacs")}">${sortOptions.map(([value,label])=>`<option value="${value}">${label}</option>`).join("")}</select></label></div></header><nav class="mlc-index" aria-label="${tr("Filtrer par initiale de l’artiste")}"></nav><div class="mlc-genres" role="group" aria-label="${tr("Filtrer les albums par genre")}" hidden></div><p class="mlc-status" role="status" aria-live="polite">${tr("Chargement des artistes…")}</p><div class="mlc-error" hidden><p>${tr("Impossible de charger les artistes.")}</p><button type="button" class="cv-btn cv-btn--secondary" data-mlc-retry>${tr("Réessayer")}</button></div><div class="mlc-content"></div><footer class="mlc-pagination"><button type="button" class="cv-btn cv-btn--secondary" data-mlc-page="-1">${tr("Précédent")}</button><p class="mlc-page-status"></p><button type="button" class="cv-btn cv-btn--secondary" data-mlc-page="1">${tr("Suivant")}</button></footer></section>`;
    const root=container.querySelector(".mlc-library"),content=root.querySelector(".mlc-content"),field=root.querySelector(".mlc-search input"),sort=root.querySelector(".mlc-sort"),status=root.querySelector(".mlc-status"),index=root.querySelector(".mlc-index"),genreBox=root.querySelector(".mlc-genres"),pagination=root.querySelector(".mlc-pagination");
    field.value=state.q || "";sort.value=state.sort || "artist";
    const art=album=>options.art(album),activeGroup=()=>model?.all.get(state.artistKey),triggers=()=>[...content.querySelectorAll(".mlc-crate-trigger")];
    const reduced=()=>matchMedia("(prefers-reduced-motion: reduce)").matches||document.documentElement.matches(".perf,.cv-reduce-motion")||document.body.classList.contains("no-animations");
    const jacket=album=>`<span class="mlc-vinyl-record" data-cv-album="${escape(album.key)}" data-cv-track="${escape(album.cover_id||"")}" aria-hidden="true"><span class="mlc-vinyl-label">${art(album)}</span><span class="mlc-vinyl-hole"></span></span><span class="mlc-vinyl-inner" aria-hidden="true"></span><span class="mlc-vinyl-jacket"><span class="mlc-browser-cover">${art(album)}</span><span class="mlc-vinyl-spine" aria-hidden="true"></span><span class="mlc-vinyl-edge" aria-hidden="true"></span><span class="mlc-vinyl-back" aria-hidden="true"></span></span>`;
    const pickerIcon=name=>`<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${({chevron:'<path d="m7 10 5 5 5-5"/>',search:'<circle cx="10.5" cy="10.5" r="6.5"/><path d="m16 16 4 4"/>',check:'<path d="m5 12 4 4L19 6"/>',close:'<path d="m6 6 12 12M18 6 6 18"/>',album:'<circle cx="12" cy="12" r="8"/><circle cx="12" cy="12" r="2"/><path d="m7 8 1-1m8 10 1-1"/>',sort:'<path d="M4 6h16M4 12h11M4 18h6"/>',genre:'<path d="M3 4h8l10 10-7 7L3 10Z"/><circle cx="7" cy="8" r="1"/>'})[name]||''}</svg>`;
    // Le select reste la source de vérité ; son habillage partage les mêmes données et événements.
    function enhancePicker(select,kind){
      if(!select)return;
      let wrap=select.closest(".mlc-picker");
      if(!wrap){
        if(select.parentElement.tagName==="LABEL"){const label=select.parentElement,slot=document.createElement("div");slot.className="mlc-picker-slot";slot.append(...label.childNodes);label.replaceWith(slot);}
        wrap=document.createElement("div");wrap.className="mlc-picker";wrap.dataset.kind=kind;select.before(wrap);wrap.append(select);
        select.hidden=true;select.tabIndex=-1;select.setAttribute("aria-hidden","true");
        const trigger=document.createElement("button");trigger.type="button";trigger.className="mlc-picker-trigger";trigger.setAttribute("aria-haspopup","dialog");trigger.setAttribute("aria-expanded","false");wrap.append(trigger);
      }
      const current=select.selectedOptions[0],album=kind==="album"?activeGroup()?.albums[+select.value]:null,title=album?.album||current?.textContent||tr("Choisir"),caption=kind==="album"?[album?.year,`${n(+select.value+1)} / ${n(select.options.length)}`].filter(Boolean).join(" · "):kind==="sort"?tr("Trier la collection"):tr("Explorer par genre");
      const trigger=wrap.querySelector("button");trigger.innerHTML=`<span class="mlc-picker-art" aria-hidden="true">${album?art(album):pickerIcon(kind)}</span><span class="mlc-picker-copy"><small>${escape(caption)}</small><strong data-no-tr>${escape(title)}</strong></span><span class="mlc-picker-chevron">${pickerIcon("chevron")}</span>`;
      trigger.setAttribute("aria-label",tr("{label} : {title}",{label:select.getAttribute("aria-label"),title}));trigger.title=title;options.bindCovers?.(wrap);
    }
    function closePicker(restore=false){
      if(!picker)return;const previous=picker;picker=null;cancelAnimationFrame(pickerFrame);pickerFrame=0;previous.trigger.setAttribute("aria-expanded","false");previous.trigger.removeAttribute("aria-controls");previous.panel.remove();if(restore&&previous.trigger.isConnected)previous.trigger.focus({preventScroll:true});
    }
    function positionPicker(){
      pickerFrame=0;if(!picker)return;
      if(!valid()||!picker.trigger.isConnected){closePicker();return;}
      const r=picker.trigger.getBoundingClientRect(),viewport=window.visualViewport,w=viewport?.width||innerWidth,h=viewport?.height||innerHeight,left=viewport?.offsetLeft||0,top=viewport?.offsetTop||0,margin=12,mobile=w<600;
      // Le clavier tactile peut masquer le bouton d'origine ; la feuille reste utilisable.
      if(!mobile&&(r.bottom<top||r.top>top+h)){closePicker();return;}
      const width=Math.min(w-margin*2,Math.max(r.width,picker.kind==="album"?440:340)),below=top+h-r.bottom-margin-8,above=r.top-top-margin-8,up=above>below&&below<340,available=mobile?h-margin*2:Math.max(140,up?above:below),maxHeight=Math.min(mobile?560:480,available);
      picker.panel.style.width=width+"px";picker.panel.style.maxHeight=maxHeight+"px";picker.panel.style.left=Math.max(left+margin,Math.min(r.left,left+w-width-margin))+"px";
      const height=picker.panel.offsetHeight;picker.panel.style.top=(mobile?top+h-height-margin:up?Math.max(top+margin,r.top-height-8):r.bottom+8)+"px";picker.panel.dataset.side=mobile?"sheet":up?"above":"below";
    }
    function updatePickerPosition(event){if(picker&&!(event?.target instanceof Node&&picker.panel.contains(event.target))&&!pickerFrame)pickerFrame=requestAnimationFrame(positionPicker);}
    function pickerRows(){
      if(!picker)return;const words=fold(picker.input.value).split(/\s+/).filter(Boolean);
      picker.matches=picker.items.filter(item=>words.every(word=>fold(item.title+" "+item.meta).includes(word)));picker.active=Math.max(0,picker.matches.findIndex(item=>item.value===picker.select.value));
      picker.list.innerHTML=picker.matches.map((item,i)=>`<div class="mlc-picker-option" role="option" id="${picker.list.id}-${i}" data-choice="${i}" aria-selected="${item.value===picker.select.value}"><span class="mlc-picker-option-art" aria-hidden="true">${item.album?art(item.album):pickerIcon(picker.kind)}</span><span class="mlc-picker-option-copy"><strong data-no-tr>${escape(item.title)}</strong><small>${escape(item.meta)}</small></span><span class="mlc-picker-check" aria-hidden="true">${pickerIcon("check")}</span></div>`).join("")||`<p class="mlc-picker-empty">${tr("Aucun résultat. Essaie une autre recherche.")}</p>`;
      const count=picker.matches.length;picker.panel.querySelector(".mlc-picker-count").textContent=picker.kind==="album"?trn(count,"{n} album","{n} albums",{n:n(count)}):tr(cvI18n.isEn&&count===1?"1 choix":"{n} choix",{n:n(count)});
      options.bindCovers?.(picker.list);activatePickerRow(picker.active,false);positionPicker();
    }
    function activatePickerRow(index,scroll=true){
      if(!picker||!picker.matches.length){picker?.input.removeAttribute("aria-activedescendant");return;}
      picker.active=Math.max(0,Math.min(index,picker.matches.length-1));picker.list.querySelectorAll("[data-choice]").forEach(row=>row.classList.toggle("is-active",+row.dataset.choice===picker.active));
      const row=picker.list.querySelector(`[data-choice="${picker.active}"]`);picker.input.setAttribute("aria-activedescendant",row.id);if(scroll)row.scrollIntoView({block:"nearest",behavior:"instant"});
    }
    function choosePickerRow(index){
      const item=picker?.matches[index];if(!item)return;const {select,kind}=picker;select.value=item.value;closePicker();select.dispatchEvent(new Event("change",{bubbles:true}));root.querySelector(`.mlc-picker[data-kind="${kind}"] .mlc-picker-trigger`)?.focus({preventScroll:true});
    }
    function openPicker(select){
      if(picker?.select===select){closePicker(true);return;}closePicker();cancelHover();cancelClose();
      const wrap=select.closest(".mlc-picker"),kind=wrap.dataset.kind,trigger=wrap.querySelector("button"),id="mlc-choice-"+(++pickerSequence),group=activeGroup();if(kind==="album")pinTray();
      const title=kind==="album"?tr("Les albums de {artist}",{artist:group.artist}):kind==="sort"?tr("Ordre des bacs"):tr("Tous les genres");
      const panel=document.createElement("section");panel.className="mlc-picker-panel";panel.dataset.kind=kind;panel.setAttribute("role","dialog");panel.setAttribute("aria-label",title);
      panel.innerHTML=`<header class="mlc-picker-head"><span><small>${kind==="album"?tr("DANS CE BAC"):tr("TA BIBLIOTHÈQUE")}</small><strong data-no-tr>${escape(title)}</strong></span><button type="button" class="mlc-picker-close" aria-label="${tr("Fermer le menu")}">${pickerIcon("close")}</button></header><div class="mlc-picker-search">${pickerIcon("search")}<input type="search" role="combobox" aria-label="${kind==="album"?tr("Chercher un album ou une année"):tr("Rechercher dans les choix")}" aria-autocomplete="list" aria-expanded="true" aria-controls="${id}" placeholder="${kind==="album"?tr("Un titre, une année…"):tr("Rechercher…")}" autocomplete="off"></div><div class="mlc-picker-list" role="listbox" id="${id}" aria-label="${escape(title)}"></div><footer class="mlc-picker-foot"><span class="mlc-picker-count" role="status"></span><span>${tr("↑ ↓ parcourir · Entrée choisir")}</span></footer>`;
      panel.id=id+"-panel";document.body.append(panel);trigger.setAttribute("aria-expanded","true");trigger.setAttribute("aria-controls",panel.id);
      const items=[...select.options].filter(option=>!option.disabled).map((option,index)=>{const album=kind==="album"?group.albums[+option.value]:null;return{value:option.value,title:album?.album||option.textContent,meta:album?[album.year,album.tracks?trn(+album.tracks,"{n} titre","{n} titres",{n:n(album.tracks)}):"",`Album ${n(index+1)}`].filter(Boolean).join(" · "):kind==="sort"?tr(({artist:"Les artistes par nom",'artist-desc':"Les artistes par nom",title:"Les albums par titre",'title-desc':"Les albums par titre",'year-desc':"Les sorties les plus récentes",'year-asc':"Les premières sorties",added:"Les nouveautés de ta bibliothèque"})[option.value]||""):tr("Filtrer la collection"),album};});
      picker={select,kind,trigger,panel,items,matches:[],active:0,input:panel.querySelector("input"),list:panel.querySelector("[role=listbox]")};pickerRows();picker.input.focus({preventScroll:true});activatePickerRow(picker.active);
      panel.querySelector(".mlc-picker-close").onclick=()=>closePicker(true);
      picker.input.addEventListener("input",()=>{pickerRows();if(picker)picker.list.scrollTop=0;});
      panel.addEventListener("pointerdown",event=>{if(event.target.closest("[data-choice]"))event.preventDefault();});
      panel.addEventListener("click",event=>{const row=event.target.closest("[data-choice]");if(row)choosePickerRow(+row.dataset.choice);});
      panel.addEventListener("pointermove",event=>{if(event.pointerType==="touch")return;const row=event.target.closest("[data-choice]");if(row)activatePickerRow(+row.dataset.choice,false);});
      panel.addEventListener("keydown",event=>{
        event.stopPropagation();if(event.key==="Escape"){event.preventDefault();event.stopImmediatePropagation();closePicker(true);return;}
        if(event.key==="Tab"){event.preventDefault();const buttons=[...document.querySelectorAll('a[href],button,input,select,textarea,[tabindex="0"]')].filter(el=>!el.disabled&&el.tabIndex>=0&&el.getClientRects().length&&!panel.contains(el)),next=buttons[buttons.indexOf(trigger)+(event.shiftKey?-1:1)];closePicker();(next||trigger).focus({preventScroll:true});return;}
        if(event.target.closest("button"))return;
        if(event.key==="Enter"){event.preventDefault();choosePickerRow(picker.active);return;}
        const step={ArrowDown:1,ArrowUp:-1,PageDown:6,PageUp:-6}[event.key];if(step){event.preventDefault();activatePickerRow(picker.active+step);}
        else if((event.ctrlKey||event.target===picker.list)&&["Home","End"].includes(event.key)){event.preventDefault();activatePickerRow(event.key==="Home"?0:picker.matches.length-1);}
      });
    }
    const outsidePicker=event=>{if(picker&&!picker.panel.contains(event.target)&&!picker.trigger.contains(event.target))closePicker();};
    document.addEventListener("pointerdown",outsidePicker,true);window.addEventListener("scroll",updatePickerPosition,true);window.addEventListener("resize",updatePickerPosition);window.visualViewport?.addEventListener("resize",updatePickerPosition);
    const activeTrigger=()=>triggers().find(button=>button.dataset.mlcArtist===state.artistKey);
    const inActiveRegion=element=>!!element&&(!!tray?.contains(element)||!!activeTrigger()?.contains(element));
    function cancelClose(){clearTimeout(closeTimer);closeTimer=0;}
    function cancelHover(){clearTimeout(hoverTimer);hoverTimer=0;hoverKey="";}
    function pinTray(){if(tray){state.pinned=true;tray.classList.add("is-pinned");cancelClose();}}
    function queueHover(trigger){
      const key=trigger.dataset.mlcArtist;if(key===state.artistKey||key===hoverKey)return;
      cancelHover();hoverKey=key;hoverTimer=setTimeout(()=>{hoverTimer=0;hoverKey="";if(valid()&&!drag&&(!state.pinned||state.artistKey===key))openCrate(key);},190);
    }
    function resetMotion(){
      if(motionTarget){motionTarget.style.removeProperty("--cv-lp-hover-x");motionTarget.style.removeProperty("--cv-lp-hover-y");motionTarget.style.removeProperty("--cv-lp-light-x");motionTarget.style.removeProperty("--cv-lp-light-y");}motionTarget=null;motionPoint=null;
    }
    function moveLight(target,event){
      if(reduced()||drag)return;if(motionTarget!==target){resetMotion();motionTarget=target;}motionPoint={x:event.clientX,y:event.clientY};
      if(motionFrame)return;motionFrame=requestAnimationFrame(()=>{motionFrame=0;if(!motionTarget?.isConnected||!motionPoint)return;const r=motionTarget.getBoundingClientRect(),x=Math.max(-1,Math.min(1,(motionPoint.x-r.left)/r.width*2-1)),y=Math.max(-1,Math.min(1,(motionPoint.y-r.top)/r.height*2-1));motionTarget.style.setProperty("--cv-lp-hover-x",`${x*5}deg`);motionTarget.style.setProperty("--cv-lp-hover-y",`${-y*4}deg`);motionTarget.style.setProperty("--cv-lp-light-x",`${(x+1)*50}%`);motionTarget.style.setProperty("--cv-lp-light-y",`${(y+1)*50}%`);});
    }
    const hoverBlocked=(key,event)=>!!hoverClosed&&(hoverClosed.key===key||Math.hypot(event.clientX-hoverClosed.x,event.clientY-hoverClosed.y)<=.5);
    function rememberIndex(){
      if(!state.artistKey)return;
      const memo=state.albumIndices ||= {};
      delete memo[state.artistKey];Object.defineProperty(memo,state.artistKey,{value:state.albumIndex||0,enumerable:true,configurable:true,writable:true});
      Object.keys(memo).slice(0,Math.max(0,Object.keys(memo).length-48)).forEach(key=>delete memo[key]);
    }
    function closeTray(returnFocus=false){
      closePicker();cancelClose();cancelHover();resetMotion();drag=null;const trigger=activeTrigger();if(returnFocus)hoverClosed={key:state.artistKey,x:pointerPoint?.x,y:pointerPoint?.y};rememberIndex();state.artistKey="";state.pinned=false;pointerRegion=null;
      tray?.remove();tray=null;triggers().forEach(button=>{button.setAttribute("aria-expanded","false");button.closest(".mlc-crate").classList.remove("is-open");});
      if(returnFocus&&trigger){suppressFocus=true;trigger.focus({preventScroll:true});suppressFocus=false;}
    }
    function scheduleClose(){
      cancelClose();if(state.pinned||state.detailOpen)return;
      closeTimer=setTimeout(()=>{if(valid()&&!state.pinned&&!drag&&!inActiveRegion(document.activeElement)&&!inActiveRegion(pointerRegion))closeTray();},650);
    }
    function placeTray(){
      if(!tray||!valid())return;
      const cards=triggers().map(button=>button.closest(".mlc-crate")),active=activeTrigger()?.closest(".mlc-crate");if(!active)return;
      // La section commune suit la rangée complète ; les bacs gardent leurs nœuds et leurs cibles.
      const columns=Math.max(1,getComputedStyle(content.querySelector(".mlc-grid")).gridTemplateColumns.trim().split(/\s+/).length),position=cards.indexOf(active),last=cards[Math.min(cards.length-1,Math.floor(position/columns)*columns+columns-1)];
      if(last.nextElementSibling!==tray){const focused=tray.contains(document.activeElement)?document.activeElement:null;last.after(tray);focused?.focus({preventScroll:true});}
    }
    function syncBrowser(focus=false){
      const group=activeGroup();if(!tray||!group)return;
      if(retainedAlbumKey){const index=group.albums.findIndex(a=>a.key===retainedAlbumKey);if(index>=0)state.albumIndex=index;retainedAlbumKey="";}
      const windowed=albumWindow(group.albums,state.albumIndex);state.albumIndex=windowed.index;rememberIndex();
      const selected=group.albums[windowed.index],stage=tray.querySelector(".mlc-browser-stage"),wanted=new Set(windowed.items.map(item=>String(item.index)));
      if(!stage.querySelector('.mlc-wood-shelf')){const shelf=document.createElement('span');shelf.className='mlc-wood-shelf';shelf.setAttribute('aria-hidden','true');stage.prepend(shelf);}
      stage.querySelectorAll(".mlc-browser-album").forEach(button=>{if(!wanted.has(button.dataset.mlcAlbumIndex))button.remove();});
      for(const item of windowed.items){
        let button=[...stage.children].find(node=>node.dataset.mlcAlbumIndex===String(item.index));
        if(!button){button=document.createElement("button");button.type="button";button.className="mlc-browser-album";button.dataset.mlcAlbumIndex=item.index;button.innerHTML=jacket(item.album)+`<span class="cv-sr-only mlc-browser-album-label" data-no-tr>${escape(item.album.album||"Album")}</span>`;stage.append(button);}
        button.dataset.cvAlbum=item.album.key;button.dataset.offset=item.offset;button.style.setProperty("--mlc-offset",item.offset);button.dataset.selected=String(item.offset===0);button.setAttribute("aria-pressed",String(item.offset===0));button.tabIndex=item.offset===0?0:-1;
        button.dataset.focusId="mlc-browser-"+item.album.key;button.setAttribute("aria-label",tr("{album}, {n} sur {total}",{album:item.album.album||"Album",n:n(item.index+1),total:n(windowed.total)}));
      }
      tray.querySelector(".mlc-tray-title").textContent=group.artist;
      tray.querySelector(".mlc-tray-meta").textContent=trn(group.albums.length,"{n} album dans ce bac","{n} albums dans ce bac",{n:n(group.albums.length)});
      tray.querySelector(".mlc-browser-title").textContent=selected?.album||"Album";
      tray.querySelector(".mlc-browser-meta").textContent=[selected?.year,selected?.tracks?trn(+selected.tracks,"{n} titre","{n} titres",{n:n(selected.tracks)}):"",`${n(windowed.index+1)} / ${n(windowed.total)}`].filter(Boolean).join(" · ");
      let source=tray.querySelector(".mlc-edition-source");if(!source){source=document.createElement("a");source.className="mlc-edition-source";source.target="_blank";source.rel="noopener noreferrer";tray.querySelector(".mlc-browser-info").append(source);}
      const edition=window.CvPhysicalEditions?.select(selected?.physical,state.format)||selected?.physical;
      source.textContent=window.CvPhysicalEditions?.title(edition)||tr("Édition à identifier");
      if(/^https:\/\/(?:www\.)?(?:musicbrainz\.org|discogs\.com)\/release\//.test(edition?.source_url||"")){source.href=edition.source_url;source.textContent+=" · "+tr("Voir l’édition ↗");source.title=edition.edition||"";}else source.removeAttribute("href");
      for(const [selector,id] of [[".mlc-browser-open","mlc-open-"+selected.key],[".mlc-browser-play","mlc-play-"+selected.key],[".mlc-tray-all","mlc-all-"+group.key],[".mlc-tray-artist","mlc-profile-"+group.key],[".mlc-tray-close","mlc-close-"+group.key],[".mlc-browser-prev","mlc-prev-"+group.key],[".mlc-browser-next","mlc-next-"+group.key]])tray.querySelector(selector).dataset.focusId=id;
      tray.querySelector(".mlc-browser-prev").disabled=windowed.index===0;tray.querySelector(".mlc-browser-next").disabled=windowed.index>=windowed.total-1;
      const jump=tray.querySelector(".mlc-browser-jump");
      if(jump.dataset.artist!==group.key){jump.innerHTML=group.albums.map((album,i)=>`<option value="${i}">${i+1}. ${escape(album.album||"Album")}${album.year?` · ${escape(album.year)}`:""}</option>`).join("");jump.dataset.artist=group.key;}
      jump.value=String(windowed.index);
      if(picker?.kind==="album")closePicker();enhancePicker(jump,"album");
      tray.querySelector(".mlc-browser-thumbs").innerHTML=windowed.items.map(item=>`<button type="button" data-mlc-jump-index="${item.index}" data-no-tr aria-label="${escape(tr("Afficher {album}",{album:item.album.album||"Album"}))}" aria-pressed="${item.offset===0}" title="${escape(item.album.album||"Album")}">${art(item.album)}<span>${item.index+1}</span></button>`).join("");
      const groupIndex=model.groups.findIndex(item=>item.key===group.key);tray.querySelector(".mlc-artist-prev").disabled=groupIndex<=0;tray.querySelector(".mlc-artist-next").disabled=groupIndex<0||groupIndex>=model.groups.length-1;
      tray.classList.toggle("is-pinned",!!state.pinned);
      window.CvPhysicalEditions?.syncTray(tray);
      options.bindCovers?.(tray);if(focus)stage.querySelector('[data-selected="true"]')?.focus({preventScroll:true});
    }
    function openCrate(key,{pin=false,focus=false}={}){
      if(!valid()||state.detailOpen||!model?.all.has(key))return;
      if(pin||focus)hoverClosed=null;
      cancelClose();cancelHover();const changed=state.artistKey!==key;
      if(!changed&&tray&&!focus){if(pin)pinTray();return;}
      if(changed){rememberIndex();state.artistKey=key;state.albumIndex=Object.hasOwn(state.albumIndices||{},key)?state.albumIndices[key]:0;state.pinned=false;}
      if(pin)state.pinned=true;
      if(!tray){tray=document.createElement("section");tray.id="mlc-artist-tray";tray.className="mlc-tray";tray.setAttribute("aria-label",tr("Parcourir les albums de l’artiste"));tray.innerHTML=`<header class="mlc-tray-head"><div><h2 class="mlc-tray-title" data-no-tr></h2><p class="mlc-tray-meta"></p></div><span class="mlc-artist-switch"><button type="button" class="mlc-artist-prev" aria-label="${tr("Artiste précédent")}">‹</button><button type="button" class="mlc-artist-next" aria-label="${tr("Artiste suivant")}">›</button></span><button type="button" class="cv-btn cv-btn--secondary mlc-tray-all">${tr("Tous les albums")}</button><button type="button" class="cv-btn cv-btn--ghost mlc-tray-artist">${tr("Voir l’artiste")}</button><button type="button" class="cv-btn cv-btn--ghost mlc-tray-close" aria-label="${tr("Fermer le bac")}">×</button></header><div class="mlc-browser"><button type="button" class="mlc-browser-arrow mlc-browser-prev" aria-label="${tr("Album précédent")}">‹</button><div class="mlc-browser-stage" role="group" aria-label="${tr("Pochettes des albums, glisser pour parcourir")}"></div><button type="button" class="mlc-browser-arrow mlc-browser-next" aria-label="${tr("Album suivant")}">›</button></div><div class="mlc-browser-info" aria-live="polite" aria-atomic="true"><h3 class="mlc-browser-title" data-no-tr></h3><p class="mlc-browser-meta"></p></div><div class="mlc-browser-browse"><div class="mlc-browser-thumbs" role="group" aria-label="${tr("Accès rapide aux pochettes")}"></div><label><span class="cv-sr-only">${tr("Aller directement à un album")}</span><select class="mlc-browser-jump" aria-label="${tr("Aller directement à un album")}"></select></label></div><p class="mlc-browser-help">${tr("Glisse les pochettes · flèches du clavier · choix direct d’un album")}</p><div class="mlc-browser-actions"><button type="button" class="cv-btn cv-btn--secondary mlc-browser-open">${tr("Ouvrir l’album")}</button><button type="button" class="cv-btn cv-btn--primary mlc-browser-play">${tr("Lire l’album")}</button></div>`;content.querySelector(".mlc-grid").append(tray);}
      if(changed)tray.querySelector(".mlc-browser-stage").replaceChildren();
      triggers().forEach(button=>{const active=button.dataset.mlcArtist===key;button.setAttribute("aria-expanded",String(active));button.closest(".mlc-crate").classList.toggle("is-open",active);});
      placeTray();syncBrowser(focus);if(focus)tray.scrollIntoView({block:"nearest",behavior:"instant"});
    }
    function selectAlbum(index,focus=false){if(!tray)return;cancelClose();pinTray();state.albumIndex=index;syncBrowser(focus);}
    function selectArtist(step){const current=model.groups.findIndex(group=>group.key===state.artistKey),next=model.groups[current+step];if(!next)return;rememberIndex();const page=Math.floor((current+step)/CRATE_PAGE);if(page!==state.page){state.page=page;state.artistKey=next.key;state.albumIndex=state.albumIndices?.[next.key]||0;state.pinned=true;render();}openCrate(next.key,{pin:true,focus:true});}
    function reset(){state.page=0;render();}
    function rebuild(){model=groupAlbums(rows,state);if(!model.genres.length)state.genre="";}
    function facets(){
      const active=document.activeElement,focus=index.contains(active)?["data-mlc-letter",active.getAttribute("data-mlc-letter")]:genreBox.contains(active)?active.matches(".mlc-genre-more")||active.closest(".mlc-picker")?["select",""]:["data-mlc-genre",active.getAttribute("data-mlc-genre")]:null;
      index.innerHTML=["",..."ABCDEFGHIJKLMNOPQRSTUVWXYZ","#"].map(letter=>`<button type="button" class="mlc-letter" data-mlc-letter="${letter}" aria-pressed="${(state.letter||"")===letter}"${letter&&!model.letters.has(letter)?" disabled":""}>${letter||tr("Tous")}</button>`).join("");
      const shown=model.genres.slice(0,7);if(state.genre&&!shown.some(genre=>fold(genre)===fold(state.genre)))shown.push(state.genre);
      genreBox.innerHTML=model.genres.length?`<button type="button" class="mlc-genre-chip" data-mlc-genre="" aria-pressed="${!state.genre}">${tr("Tous les genres")}</button>${shown.map(genre=>`<button type="button" class="mlc-genre-chip" data-mlc-genre="${escape(genre)}" aria-pressed="${fold(state.genre)===fold(genre)}" data-no-tr>${escape(genre)}</button>`).join("")}${model.genres.length>7?`<select class="mlc-genre-more" aria-label="${tr("Choisir un autre genre")}"><option value="">${tr("Autres genres…")}</option>${model.genres.map(genre=>`<option value="${escape(genre)}"${fold(state.genre)===fold(genre)?" selected":""}>${escape(genre)}</option>`).join("")}</select>`:""}`:"";
      enhancePicker(genreBox.querySelector("select"),"genre");
      if(focus){const next=focus[0]==="select"?genreBox.querySelector(".mlc-picker-trigger"):[...root.querySelectorAll(`[${focus[0]}]`)].find(button=>button.getAttribute(focus[0])===focus[1]);next?.focus({preventScroll:true});}
    }
    function albumCards(albums){buttonsAlbums=new Map(albums.map(album=>[String(album.key),album]));return albums.map(options.albumCard).join("");}
    function render(){
      if(!valid())return;closePicker();cancelClose();cancelHover();resetMotion();drag=null;tray=null;pointerRegion=null;hoverClosed=null;rebuild();facets();
      const detail=state.detailOpen?activeGroup():null;if(state.detailOpen&&!detail)state.detailOpen=false;
      root.dataset.view=detail?"artist":"crates";root.querySelector(".mlc-header").hidden=!!detail;index.hidden=!!detail;genreBox.hidden=!!detail||!model.genres.length;
      root.dataset.cvFormat=state.format||'all';
      let formats=root.querySelector(".mlc-format-tabs");if(!formats){formats=document.createElement("nav");formats.className="mlc-format-tabs";formats.setAttribute("aria-label",tr("Support des albums"));index.before(formats);}
      const counts=formatCounts(rows);
      formats.innerHTML=[["all",tr("Tous les albums")],["vinyl",tr("Vinyles")],["cd","CD"],["unknown",tr("À identifier")]].map(([key,label])=>`<button type="button" data-mlc-format="${key}" aria-pressed="${(state.format||"all")===key}">${label}<span>${n(counts[key])}</span></button>`).join("");
      let page;
      if(detail){
        const words=fold(state.albumQ).split(/\s+/).filter(Boolean),albums=detail.albums.filter(album=>words.every(word=>fold(album.album).includes(word)));
        page=pageSlice(albums,state.albumPage,ALBUM_PAGE);state.albumPage=page.page;
        content.innerHTML=`<header class="mlc-detail-head"><button type="button" class="cv-btn cv-btn--ghost mlc-back" data-focus-id="mlc-back-${escape(detail.key)}">${tr("← Retour aux bacs")}</button><h2 class="mlc-artist-title" data-no-tr>${escape(detail.artist)}</h2><p class="mlc-artist-count">${trn(detail.albums.length,"{n} album dans ta bibliothèque","{n} albums dans ta bibliothèque",{n:n(detail.albums.length)})}</p><button type="button" class="cv-btn cv-btn--ghost mlc-detail-artist" data-focus-id="mlc-detail-profile-${escape(detail.key)}">${tr("Voir l’artiste")}</button></header><div class="mlc-detail-tools"><label><span class="cv-sr-only">${escape(tr("Rechercher dans les albums de {artist}",{artist:detail.artist}))}</span><input type="search" class="mlc-album-search" placeholder="${tr("Rechercher dans ce bac…")}" value="${escape(state.albumQ||"")}"></label></div><div class="mlc-album-grid">${albumCards(page.items)}</div>`;
      }else{
        page=pageSlice(model.groups,state.page,CRATE_PAGE);state.page=page.page;buttonsAlbums.clear();
        content.innerHTML=`<div class="mlc-grid">${page.items.map(group=>`<article class="mlc-crate"><button type="button" class="mlc-crate-trigger" data-mlc-artist="${escape(group.key)}" data-focus-id="mlc-artist-${escape(group.key)}" aria-expanded="false" aria-controls="mlc-artist-tray" aria-label="${escape(tr("Parcourir le bac de {artist}, {n} albums",{artist:group.artist,n:n(group.albums.length)}))}"><span class="mlc-crate-art" aria-hidden="true"><span class="mlc-crate-back"></span><span class="mlc-divider-letter">${escape(group.letter)}</span><span class="mlc-divider-artist" data-no-tr>${escape(group.artist)}</span><span class="mlc-sleeves">${group.albums.slice(0,PREVIEWS).reverse().map((album,i,array)=>`<span class="mlc-sleeve" data-layer="${array.length-1-i}">${art(album)}</span>`).join("")}</span><span class="mlc-crate-front"></span></span><span class="mlc-crate-caption"><strong data-no-tr>${escape(group.artist)}</strong><span>${trn(group.albums.length,"{n} album","{n} albums",{n:n(group.albums.length)})}${group.visible.length!==group.albums.length?` · ${trn(group.visible.length,"{n} résultat","{n} résultats",{n:n(group.visible.length)})}`:""}</span></span></button></article>`).join("")}</div>`;
        if(state.artistKey&&page.items.some(group=>group.key===state.artistKey))openCrate(state.artistKey);else{rememberIndex();state.artistKey="";state.pinned=false;}
      }
      if(!page.total)content.insertAdjacentHTML("beforeend",`<p class="music-hint mlc-empty">${tr("Aucun album ne correspond à ta recherche.")}</p>`);
      status.textContent=detail?(state.albumQ?trn(page.total,"{n} album trouvés","{n} albums trouvés",{n:n(page.total)}):trn(page.total,"{n} album","{n} albums",{n:n(page.total)})):`${trn(model.matched,"{n} album","{n} albums",{n:n(model.matched)})} · ${trn(model.groups.length,"{n} artiste","{n} artistes",{n:n(model.groups.length)})}`;
      pagination.hidden=page.pages<=1;pagination.querySelector(".mlc-page-status").textContent=tr("{from}–{to} sur {total} · page {page} / {pages}",{from:n(page.from),to:n(page.to),total:n(page.total),page:n(page.page+1),pages:n(page.pages)});
      pagination.querySelector('[data-mlc-page="-1"]').disabled=page.page===0;pagination.querySelector('[data-mlc-page="1"]').disabled=page.page>=page.pages-1;
      content.querySelectorAll(".malbum[data-key]").forEach(card=>{card.dataset.focusId="mlc-album-"+card.dataset.key;});
      content.querySelectorAll(".mlc-sleeve[data-layer]").forEach(sleeve=>{const group=model.all.get(sleeve.closest(".mlc-crate-trigger")?.dataset.mlcArtist),album=group?.albums[+sleeve.dataset.layer];if(album){sleeve.dataset.cvAlbum=album.key;sleeve.dataset.cvTrack=album.cover_id||"";}});
      options.bindCovers?.(content);root.setAttribute("aria-busy","false");
    }
    root.addEventListener("click",event=>{if(performance.now()<suppressClickUntil&&event.target.closest(".mlc-browser-stage")){event.preventDefault();event.stopImmediatePropagation();}},true);
    root.addEventListener("click",event=>{
      const target=event.target.closest("button");if(!target||!root.contains(target))return;
      if(target.classList.contains("mlc-picker-trigger")){event.preventDefault();event.stopPropagation();openPicker(target.closest(".mlc-picker").querySelector("select"));return;}
      if(target.hasAttribute("data-mlc-retry")){init(true);return;}if(!model)return;
      if(target.hasAttribute("data-mlc-format")){state.format=target.dataset.mlcFormat;state.page=state.albumPage=0;render();init(true);return;}
      if(target.hasAttribute("data-mlc-letter")){state.letter=target.dataset.mlcLetter;reset();}
      else if(target.hasAttribute("data-mlc-genre")){state.genre=target.dataset.mlcGenre;reset();}
      else if(target.hasAttribute("data-mlc-page")){const key=state.detailOpen?"albumPage":"page";state[key]=(+state[key]||0)+(+target.dataset.mlcPage);render();content.scrollIntoView({block:"start",behavior:"instant"});}
      else if(target.hasAttribute("data-mlc-artist"))openCrate(target.dataset.mlcArtist,{pin:true,focus:true});
      else if(target.hasAttribute("data-mlc-album-index"))selectAlbum(+target.dataset.mlcAlbumIndex,true);
      else if(target.hasAttribute("data-mlc-jump-index"))selectAlbum(+target.dataset.mlcJumpIndex,true);
      else if(target.classList.contains("mlc-artist-prev"))selectArtist(-1);
      else if(target.classList.contains("mlc-artist-next"))selectArtist(1);
      else if(target.classList.contains("mlc-tray-close"))closeTray(true);
      else if(target.classList.contains("mlc-browser-prev"))selectAlbum(state.albumIndex-1);
      else if(target.classList.contains("mlc-browser-next"))selectAlbum(state.albumIndex+1);
      else if(target.matches(".mlc-browser-open,.mlc-browser-play")){const album=activeGroup()?.albums[state.albumIndex];if(album)options.openAlbum(album,target.classList.contains("mlc-browser-play"),cloneState(state));}
      else if(target.matches(".mlc-tray-artist,.mlc-detail-artist")){const group=activeGroup();if(group)options.openArtist?.(group.artist,cloneState(state));}
      else if(target.classList.contains("mlc-tray-all")){const before=cloneState(state);state.detailOpen=true;state.albumQ="";state.albumPage=0;if(options.navigate)options.navigate(before,cloneState(state));else render();}
      else if(target.classList.contains("mlc-back")){if(options.back)options.back();else{state.detailOpen=false;render();}}
    });
    content.addEventListener("click",event=>{const card=event.target.closest(".malbum[data-key]");if(card&&content.contains(card)){const album=buttonsAlbums.get(card.dataset.key);if(album)options.openAlbum(album,!!event.target.closest(".malbum-play"),cloneState(state));}});
    root.addEventListener("keydown",event=>{
      if(event.target.matches("input,select,textarea"))return;
      if(event.target.closest(".mlc-picker")){if(["ArrowDown","ArrowUp"].includes(event.key)){event.preventDefault();event.stopImmediatePropagation();openPicker(event.target.closest(".mlc-picker").querySelector("select"));}return;}
      const trigger=event.target.closest(".mlc-crate-trigger"),inside=!!event.target.closest(".mlc-tray"),card=event.target.closest(".malbum[data-key]");
      if(event.key==="Escape"&&tray){event.preventDefault();event.stopImmediatePropagation();closeTray(true);return;}
      if(trigger&&event.key==="ArrowDown"){event.preventDefault();event.stopImmediatePropagation();openCrate(trigger.dataset.mlcArtist,{pin:true,focus:true});return;}
      if((inside||trigger?.dataset.mlcArtist===state.artistKey)&&["ArrowLeft","ArrowRight","Home","End"].includes(event.key)){
        event.preventDefault();event.stopImmediatePropagation();selectAlbum(event.key==="Home"?0:event.key==="End"?activeGroup().albums.length-1:state.albumIndex+(event.key==="ArrowLeft"?-1:1),true);return;
      }
      if((inside||trigger)&&["Enter"," "].includes(event.key)){event.preventDefault();event.stopImmediatePropagation();if(!event.repeat)event.target.closest("button")?.click();return;}
      if(card&&event.target===card&&["Enter"," "].includes(event.key)){event.preventDefault();event.stopImmediatePropagation();card.click();}
    });
    // Le glissement natif d'une image interrompt les gestes de navigation des pochettes.
    root.addEventListener("dragstart",event=>{if(event.target.closest(".mlc-browser-stage,.mlc-crate-art"))event.preventDefault();});
    root.addEventListener("pointerdown",event=>{
      lastPointer=event.pointerType;
      const stage=event.target.closest(".mlc-browser-stage");if(!stage||event.button!==0||!event.isPrimary)return;
      drag={id:event.pointerId,stage,x:event.clientX,y:event.clientY,at:performance.now(),dx:0,claimed:false};cancelClose();resetMotion();cancelAnimationFrame(motionFrame);motionFrame=0;
    });
    root.addEventListener("pointerover",event=>{
      if(event.pointerType==="touch")return;pointerRegion=event.target;pointerPoint={x:event.clientX,y:event.clientY};const trigger=event.target.closest(".mlc-crate-trigger");if(trigger&&hoverBlocked(trigger.dataset.mlcArtist,event))return;
      if(trigger&&(!state.pinned||trigger.dataset.mlcArtist===state.artistKey)){cancelClose();queueHover(trigger);}else if(inActiveRegion(event.target))cancelClose();else scheduleClose();
    });
    function releaseHover(event,target){
      if(!hoverClosed)return;
      if(!Number.isFinite(hoverClosed.x)||!Number.isFinite(hoverClosed.y)){hoverClosed=null;return;}
      const distance=Math.hypot(event.clientX-hoverClosed.x,event.clientY-hoverClosed.y),trigger=triggers().find(button=>button.dataset.mlcArtist===hoverClosed.key),dp=parseFloat(getComputedStyle(root).getPropertyValue("--cv-dp"))||1;
      // Une variation du DOM sous une souris immobile n'est pas un nouveau survol volontaire.
      if(distance>6*dp||(distance>.5&&!trigger?.contains(target)))hoverClosed=null;
    }
    root.addEventListener("pointermove",event=>{
      if(drag&&event.pointerId===drag.id){
        const dx=event.clientX-drag.x,dy=event.clientY-drag.y;
        if(!drag.claimed){if(Math.abs(dy)>12&&Math.abs(dy)>Math.abs(dx)){drag=null;return;}if(Math.abs(dx)<9||Math.abs(dx)<Math.abs(dy)*1.15)return;drag.claimed=true;pinTray();drag.stage.classList.add("is-dragging");drag.stage.setPointerCapture(event.pointerId);}
        event.preventDefault();event.stopPropagation();drag.dx=dx;const limit=drag.stage.clientWidth*.42,edge=state.albumIndex===0&&dx>0||state.albumIndex===activeGroup().albums.length-1&&dx<0,offset=Math.max(-limit,Math.min(limit,edge?dx*.25:dx));
        motionPoint={dx:offset};if(!motionFrame)motionFrame=requestAnimationFrame(()=>{motionFrame=0;if(drag?.claimed&&motionPoint){drag.stage.style.setProperty("--cv-lp-drag",`${motionPoint.dx}px`);drag.stage.style.setProperty("--cv-lp-drag-angle",`${reduced()?0:Math.max(-7,Math.min(7,-motionPoint.dx/24))}deg`);}});return;
      }
      if(event.pointerType==="touch")return;releaseHover(event,event.target);pointerPoint={x:event.clientX,y:event.clientY};const trigger=event.target.closest(".mlc-crate-trigger");
      if(trigger&&!hoverBlocked(trigger.dataset.mlcArtist,event)&&(!state.pinned||trigger.dataset.mlcArtist===state.artistKey))queueHover(trigger);
      const target=event.target.closest('.mlc-browser-album[data-selected="true"],.mlc-crate-art');if(target)moveLight(target,event);else resetMotion();
    });
    function finishDrag(event){
      if(!drag||event.pointerId!==drag.id)return;const gesture=drag;drag=null;cancelAnimationFrame(motionFrame);motionFrame=0;motionPoint=null;
      if(gesture.stage.hasPointerCapture(event.pointerId))gesture.stage.releasePointerCapture(event.pointerId);
      gesture.stage.classList.remove("is-dragging");gesture.stage.style.removeProperty("--cv-lp-drag");gesture.stage.style.removeProperty("--cv-lp-drag-angle");
      if(!gesture.claimed)return;suppressClickUntil=performance.now()+350;
      if(event.type!=="pointercancel"&&(Math.abs(gesture.dx)>Math.min(80,gesture.stage.clientWidth*.16)||Math.abs(gesture.dx)>24&&Math.abs(gesture.dx)/(performance.now()-gesture.at)>.45))selectAlbum(state.albumIndex+(gesture.dx<0?1:-1));
    }
    root.addEventListener("pointerup",finishDrag);root.addEventListener("pointercancel",finishDrag);
    root.addEventListener("pointerout",event=>{if(event.pointerType==="touch"||drag)return;const from=event.target.closest(".mlc-crate-trigger"),to=event.relatedTarget?.closest?.(".mlc-crate-trigger");if(from!==to)cancelHover();releaseHover(event,event.relatedTarget);pointerRegion=event.relatedTarget;if(inActiveRegion(pointerRegion))cancelClose();else{resetMotion();scheduleClose();}});
    root.addEventListener("focusin",event=>{const trigger=event.target.closest(".mlc-crate-trigger");if(trigger&&!suppressFocus)openCrate(trigger.dataset.mlcArtist,{pin:lastPointer==="touch"});if(inActiveRegion(event.target))cancelClose();});
    root.addEventListener("focusout",scheduleClose);
    root.addEventListener("wheel",event=>{if(!event.target.closest(".mlc-tray")||!tray)return;const horizontal=Math.abs(event.deltaX)>Math.abs(event.deltaY),delta=horizontal?event.deltaX:event.shiftKey?event.deltaY:0;if(!delta)return;event.preventDefault();event.stopPropagation();if(!root._mlcWheelAt||performance.now()-root._mlcWheelAt>160){root._mlcWheelAt=performance.now();selectAlbum(state.albumIndex+(delta>0?1:-1));}},{passive:false});
    root.addEventListener("change",event=>{if(event.target===sort){state.sort=sort.value;enhancePicker(sort,"sort");reset();}else if(event.target.matches(".mlc-genre-more")){state.genre=event.target.value;reset();}else if(event.target.matches(".mlc-browser-jump"))selectAlbum(+event.target.value);});
    field.addEventListener("input",()=>{state.q=field.value;clearTimeout(timer);timer=setTimeout(reset,140);});
    content.addEventListener("input",event=>{if(!event.target.matches(".mlc-album-search"))return;const input=event.target;state.albumQ=input.value;state.albumPage=0;clearTimeout(timer);timer=setTimeout(()=>{const start=input.selectionStart;render();const next=content.querySelector(".mlc-album-search");next?.focus({preventScroll:true});try{next?.setSelectionRange(start,start);}catch(_){}},140);});
    const resize=()=>{if(!resizeFrame)resizeFrame=requestAnimationFrame(()=>{resizeFrame=0;placeTray();});};
    const observer=window.ResizeObserver?new ResizeObserver(resize):null;if(observer)observer.observe(content);else window.addEventListener("resize",resize);
    async function init(retry){
      const selectedKey=activeGroup()?.albums?.[state.albumIndex]?.key;
      if(!rows?.length)root.setAttribute("aria-busy","true");root.querySelector(".mlc-error").hidden=true;
      if(retry)caches.delete(String(options.cacheKey||"library"));
      try{const fresh=await load(options);if(!valid())return;window.CvVinylAppearance?.rememberAlbums(fresh);if(rows?.length&&JSON.stringify(rows)===JSON.stringify(fresh)){root.setAttribute("aria-busy","false");return;}retainedAlbumKey=selectedKey||"";rows=fresh;if(window.CvLiveDom)CvLiveDom.paint(content,render);else render();}catch(_){if(valid()){root.setAttribute("aria-busy","false");root.querySelector(".mlc-error").hidden=false;status.textContent=tr("Les artistes sont momentanément indisponibles.");if(!rows?.length)pagination.hidden=true;}}
    }
    const editionsChanged=()=>{
      if(!valid()||drag)return;
      if(state.format&&state.format!=="all"){if(window.CvLiveDom)CvLiveDom.paint(root,render);else render();return;}
      const counts=formatCounts(rows);
      root.querySelectorAll("[data-mlc-format] span").forEach(el=>el.textContent=n(counts[el.parentElement.dataset.mlcFormat]));
      const selected=activeGroup()?.albums[state.albumIndex],source=tray?.querySelector(".mlc-edition-source");if(source&&selected){source.textContent=window.CvPhysicalEditions?.title(selected.physical)||tr("Édition à identifier");if(selected.physical?.source_url){source.href=selected.physical.source_url;source.textContent+=" · "+tr("Voir l’édition ↗");}}
    };
    document.addEventListener("cv:physical-editions",editionsChanged);
    enhancePicker(sort,"sort");init(false);
    return {destroy(){dead=true;document.removeEventListener("cv:physical-editions",editionsChanged);closePicker();document.removeEventListener("pointerdown",outsidePicker,true);window.removeEventListener("scroll",updatePickerPosition,true);window.removeEventListener("resize",updatePickerPosition);window.visualViewport?.removeEventListener("resize",updatePickerPosition);hoverClosed=null;pointerPoint=null;drag=null;clearTimeout(timer);cancelClose();cancelHover();resetMotion();cancelAnimationFrame(motionFrame);cancelAnimationFrame(resizeFrame);observer?.disconnect();window.removeEventListener("resize",resize);},refresh(){return init(true);},getState(){return cloneState(state);}};
  }
  window.CvMusicLibraryCrates=Object.freeze({mount,groupAlbums,pageSlice,albumWindow,ownerOf,letterOf,albumGenres,limits:Object.freeze({crates:CRATE_PAGE,albums:ALBUM_PAGE,previews:PREVIEWS,browser:BROWSER_RADIUS*2+1}),invalidate(){caches.clear();}});
})();
