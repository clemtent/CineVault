/* Scans sourcés et repli local explicite lorsque le disque n'a pas de scan. */
(() => {
  "use strict";
  const albums=new Map(),albumRows=new Map(),docs=new Map(),choices=new Map();
  const artUrl=value=>/^\/api\/music\/edition-art\/[0-9a-f]{64}(?:-surface)?$/.test(value||"")?value:"";
  function localCover(node){
    const id=node.closest('[data-cv-track]')?.dataset.cvTrack||node.querySelector('[data-cv-track]')?.dataset.cvTrack;
    if(/^[a-z0-9._:-]{1,200}$/i.test(id||""))return '/api/music/cover/'+encodeURIComponent(id);
    for(const image of node.querySelectorAll('img:not(.cv-edition-front):not(.cv-edition-medium):not(.cv-cd-booklet)')){
      try{const u=new URL(image.getAttribute('src'),location.href);if(u.origin===location.origin&&/^\/api\/music\/cover\/[a-z0-9._:%-]+$/i.test(u.pathname))return u.pathname;}catch(_){}
    }
    return '';
  }
  const type=value=>value?.status==="found"&&["vinyl","cd"].includes(value.media_type)?value.media_type:"unknown";
  const formats=value=>['vinyl','cd'].filter(kind=>value?.editions?.[kind]?.status==='found'||type(value)===kind);
  const select=(value,kind)=>value?.editions?.[kind]?{...value,...value.editions[kind],editions:value.editions,available_formats:formats(value)}:value;
  const choiceKey=value=>[value?.artist,value?.album].map(v=>String(v||'').normalize('NFKC').toLocaleLowerCase()).join('\x1f');
  const forNode=(node,value)=>{const forced=node.closest('[data-cv-format]')?.dataset.cvFormat||value?.selected_format;return select(value,['vinyl','cd'].includes(forced)?forced:choices.get(choiceKey(value))||value?.media_type);};
  const title=value=>type(value)==="vinyl"?"Vinyle":type(value)==="cd"?"CD":"Édition à identifier";
  const escape=v=>String(v||"").replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
  let gallery;
  function openEdition(data){
    gallery?.remove();gallery=document.createElement("dialog");gallery.className="cv-edition-gallery";gallery.setAttribute("aria-label","Visuels de l’édition");
    const roles={front:"Pochette",back:"Dos",medium:"Disque",liner:"Sous-pochette",spine:"Tranche"},images=Object.entries(roles).filter(([key])=>artUrl(data.artwork?.[key]?.url));
    gallery.innerHTML=`<button type="button" class="cv-edition-gallery-close" aria-label="Fermer">×</button><small>${escape(title(data))} · ÉDITION RÉPERTORIÉE</small><h2>${escape(data.album||"Visuels de l’édition")}</h2><p>${escape(data.artist||"")}<br>${escape(data.edition||"")}</p><div class="cv-edition-gallery-grid">${images.map(([key,label])=>{const a=data.artwork[key],url=API.withTk(artUrl(a.original_url)||artUrl(a.url));return `<figure><a href="${escape(url)}" target="_blank" rel="noopener noreferrer"><img src="${escape(API.withTk(artUrl(a.url)))}" alt="${escape(label)}" loading="lazy"></a><figcaption>${label}${a.width?` · ${a.width} × ${a.height}`:""}<a href="${escape(url)}" target="_blank" rel="noopener noreferrer">Ouvrir l’original ↗</a></figcaption></figure>`;}).join("")}</div>${!images.length?"<p>Les scans de cette édition ne sont pas disponibles dans les sources consultées. La pochette locale et un support neutre sont conservés.</p>":!data.artwork.medium?"<p>Le scan du disque n’est pas disponible pour cette édition.</p>":""}<p>Une édition candidate correspondante est affichée ; elle n’identifie pas un exemplaire physique que tu posséderais.</p>${/^https:\/\/(?:www\.)?(?:musicbrainz\.org|discogs\.com)\/release\//.test(data.source_url||"")?`<a class="cv-edition-gallery-provenance" href="${escape(data.source_url)}" target="_blank" rel="noopener noreferrer">Voir l’édition sur ${/discogs/.test(data.source_url)?"Discogs":"MusicBrainz"} ↗</a>`:""}`;
    if(!data.artwork?.medium){for(const paragraph of gallery.querySelectorAll('p'))if(paragraph.textContent.includes('support neutre')||paragraph.textContent.includes('scan du disque'))paragraph.textContent=type(data)==='cd'?'Le scan original du disque est indisponible. La pochette de l’album est adaptée au disque dans le lecteur ; ce visuel adapté est signalé dans la bibliothèque.':'Le scan original de ce vinyle est indisponible. La pochette de l’album est utilisée sur l’étiquette centrale du disque noir. Ce repli ne représente pas le véritable pressage.';}
    document.body.append(gallery);gallery.querySelector("button").onclick=()=>gallery.close();gallery.showModal();
  }
  function remember(rows){for(const album of rows||[])if(album.key)albums.set(String(album.key),album.physical||{});while(albums.size>6000)albums.delete(albums.keys().next().value);}
  const rowsByTrack=new Map(),identity=v=>String(v||"").normalize("NFKD").replace(/[\u0300-\u036f]/g,"").toLocaleLowerCase().replace(/[^\p{L}\p{N}]/gu,"");
  function rememberRows(rows){remember(rows);for(const row of rows||[]){if(row.key)albumRows.set(String(row.key),row);if(row.cover_id){let refs=rowsByTrack.get(String(row.cover_id));if(!refs){refs=new Map();rowsByTrack.set(String(row.cover_id),refs);}refs.set(row.key,row);}}while(rowsByTrack.size>6000)rowsByTrack.delete(rowsByTrack.keys().next().value);while(albumRows.size>6000)albumRows.delete(albumRows.keys().next().value);}
  function acceptAlbum(key,data){const row=albumRows.get(String(key));if(!row||data.status==="pending"||JSON.stringify(row.physical||{})===JSON.stringify(data))return [];row.physical=data;albums.set(String(key),data);return [key];}
  function accept(id,data){
    const changed=[];if(data.status!=="found")return changed;
    for(const row of rowsByTrack.get(String(id))?.values()||[]){
      if(identity(row.album)!==identity(data.album)||identity(row.album_artist||row.artist)!==identity(data.artist))continue;
      if(JSON.stringify(row.physical||{})===JSON.stringify(data))continue;
      row.physical=data;albums.set(String(row.key),data);changed.push(row.key);
    }
    return changed;
  }
  function album(node){return albums.get(node.closest("[data-cv-album]")?.dataset.cvAlbum);}
  function img(host,cls,src){
    let image=host?.querySelector(":scope > ."+cls);
    if(!host)return;
    if(!src){image?.remove();return;}
    if(!image){image=host.ownerDocument.createElement("img");image.className=cls;image.alt="";image.decoding="async";image.loading="eager";image.dataset.cvLoaded='false';
      image.onload=()=>{image.dataset.cvLoaded='true';if(cls==='cv-edition-medium')host.dataset.cvMediumArt='true';};
      image.onerror=()=>{if(image._cvFallback){const fallback=image._cvFallback;image._cvFallback=null;fallback();}else{if(cls==='cv-edition-medium')host.dataset.cvMediumArt='false';image.remove();}};host.append(image);}
    const url=typeof API!=="undefined"?API.withTk(src):src;
    if(image.getAttribute("src")!==url){image._cvFallback=null;image.dataset.cvLoaded='false';image.src=url;}
    return image;
  }
  function editionTools(node){return node.closest('.music-album-panorama')?.querySelector('.music-album-edition-tools')||node;}
  function toggleCase(node){
    const open=node.dataset.cvCaseOpen!=="true";node.dataset.cvCaseOpen=String(open);
    const button=editionTools(node).querySelector(".cv-cd-toggle");if(button){button.setAttribute("aria-pressed",String(open));button.textContent=open?"Fermer le boîtier":"Ouvrir le boîtier";}
    syncTray(node.closest(".mlc-tray"));
  }
  function formatControl(host,node,value){
    if(!host)return;
    let control=host.querySelector(':scope > .cv-edition-format-switch');
    const supported=formats(value),forced=node.closest('[data-cv-format]')?.dataset.cvFormat||value?.selected_format;
    if(supported.length<2||['vinyl','cd'].includes(forced)){control?.remove();return;}
    if(!control){control=host.ownerDocument.createElement('div');control.className='cv-edition-format-switch';control.setAttribute('role','group');control.setAttribute('aria-label','Support de cet album');if(host.id==='pip-appearance-panel')host.append(control);else host.prepend(control);}
    const selected=type(forNode(node,value));
    for(const kind of supported){let button=control.querySelector(`[data-cv-format-choice="${kind}"]`);if(!button){button=host.ownerDocument.createElement('button');button.type='button';button.dataset.cvFormatChoice=kind;button.textContent=kind==='cd'?'CD':'Vinyle';control.append(button);}
      button.setAttribute('aria-pressed',String(selected===kind));button.onkeydown=e=>{if([' ','Enter'].includes(e.key))e.stopPropagation();};button.onclick=e=>{e.preventDefault();e.stopPropagation();choices.set(choiceKey(value),kind);window.CvVinylAppearance?.refresh();};}
  }
  function syncTray(tray){
    if(!tray)return;
    const selected=tray.querySelector('.mlc-browser-album[data-selected="true"]'),actions=tray.querySelector(".mlc-browser-actions");
    const physical=selected&&album(selected);if(physical){formatControl(actions,selected,physical);const value=forNode(selected,physical),source=tray.querySelector('.mlc-edition-source');if(source){source.textContent=title(value)+(value.source_url?' · Voir l’édition ↗':'');if(value.source_url)source.href=value.source_url;else source.removeAttribute('href');}}
    let button=actions?.querySelector(".cv-cd-toggle");
    if(selected?.dataset.cvMedia==="cd"&&!button){button=tray.ownerDocument.createElement("button");button.type="button";button.className="cv-btn cv-btn--secondary cv-cd-toggle";actions?.prepend(button);}
    if(button){const cd=selected?.dataset.cvMedia==="cd",open=selected?.dataset.cvCaseOpen==="true";button.hidden=!cd;button.setAttribute("aria-pressed",String(open));button.textContent=open?"Fermer le boîtier":"Ouvrir le boîtier";button.onclick=e=>{e.stopPropagation();if(cd)toggleCase(selected);};}
    let note=tray.querySelector('.cv-cd-art-note');const adapted=selected?.querySelector('.mlc-vinyl-record')?.dataset.cvDiscImage==='adapted';
    if(adapted&&!note){note=tray.ownerDocument.createElement('p');note.className='cv-cd-art-note';tray.querySelector('.mlc-browser-info')?.append(note);}
    if(note){note.hidden=!adapted;note.textContent='Pochette adaptée au disque · scan original indisponible';}
    tray.querySelectorAll('.mlc-browser-album:not([data-selected="true"])').forEach(node=>{delete node.dataset.cvCaseOpen;});
  }
  function cdCase(node,data){
    if(!node.matches(".mlc-browser-album,.malbum"))return;
    const artist=node.matches(".mlc-browser-album"),frame=node.querySelector(".mlc-browser-cover,.malbum-cover");if(!frame)return;
    const shell=artist?node:frame,doc=node.ownerDocument;
    if(!node._cvCdLeaveBound){node._cvCdLeaveBound=true;node.addEventListener("pointerleave",()=>{if(node.dataset.cvCaseOpen==="false")delete node.dataset.cvCaseOpen;});}
    let lid=artist?node.querySelector(".mlc-vinyl-jacket"):frame.querySelector(":scope > .cv-cd-lid");
    if(!lid){lid=doc.createElement("span");lid.className="cv-cd-lid";for(const child of [...frame.children])if(child.matches("img,.ph-grad,.malbum-ph"))lid.append(child);frame.prepend(lid);}
    lid.classList.add("cv-cd-lid");shell.classList.add("cv-cd-shell");
    if(!lid.querySelector(":scope > .cv-cd-lid-inside")){const inside=doc.createElement("span");inside.className="cv-cd-lid-inside";inside.setAttribute("aria-hidden","true");lid.append(inside);}
    const front=artUrl(data.artwork?.front?.url)||localCover(node);
    img(lid.querySelector(".cv-cd-lid-inside"),"cv-cd-booklet",artUrl(data.artwork?.liner?.url)||front);
    if(!shell.querySelector(":scope > .cv-cd-tray")){const tray=doc.createElement("span");tray.className="cv-cd-tray";tray.setAttribute("aria-hidden","true");tray.innerHTML='<span class="cv-cd-well"></span><span class="cv-cd-hinge"></span><span class="cv-cd-spindle"></span>';shell.prepend(tray);}
    if(!artist){
      const discs=shell.querySelectorAll(":scope > .cv-cd-tray > .cv-cd-disc");discs.forEach((disc,i)=>{if(i)disc.remove();});
      let disc=discs[0];if(!disc){disc=doc.createElement("span");disc.className="cv-cd-disc";disc.setAttribute("aria-hidden","true");shell.querySelector(".cv-cd-tray").append(disc);}
      const scan=artUrl(data.artwork?.medium?.url),image=img(disc,"cv-edition-medium",scan||front);disc.dataset.cvDiscImage=scan?'scan':front?'adapted':'none';
      if(image)image.dataset.cvAdapted=String(!scan);
      if(image&&scan&&front)image._cvFallback=()=>{disc.dataset.cvDiscImage='adapted';image.dataset.cvAdapted='true';image.dataset.cvLoaded='false';image.src=typeof API!=='undefined'?API.withTk(localCover(node)||front):localCover(node)||front;};
      const tools=editionTools(node);let button=tools.querySelector(".cv-cd-toggle");if(!button){button=doc.createElement("button");button.type="button";button.className="cv-cd-toggle";button.setAttribute("aria-pressed","false");button.textContent="Ouvrir le boîtier";button.onclick=e=>{e.stopPropagation();toggleCase(node);};button.onkeydown=e=>{if([" ","Enter"].includes(e.key))e.stopPropagation();};tools.append(button);}
    }else syncTray(node.closest(".mlc-tray"));
  }
  function removeCdCase(node){
    if(!node)return;
    delete node.dataset.cvCaseOpen;
    const shell=node.matches(".mlc-browser-album")?node:node.querySelector(".malbum-cover");if(!shell?.classList.contains("cv-cd-shell"))return;
    shell.classList.remove("cv-cd-shell");shell.querySelector(":scope > .cv-cd-tray")?.remove();
    const lid=shell.querySelector(":scope > .cv-cd-lid");if(lid){lid.querySelector(":scope > .cv-cd-lid-inside")?.remove();if(lid.classList.contains("mlc-vinyl-jacket"))lid.classList.remove("cv-cd-lid");else{while(lid.firstChild)shell.insertBefore(lid.firstChild,lid);lid.remove();}}
    editionTools(node).querySelector(".cv-cd-toggle")?.remove();syncTray(node.closest(".mlc-tray"));
  }
  function paint(node,data){
    const collection=data;data=forNode(node,data);
    const kind=type(data),pip=node.closest(".pip-root"),albumNode=node.closest(".mlc-browser-album,.malbum,.mlc-sleeve");
    node.dataset.cvMedia=kind;
    if(albumNode)albumNode.dataset.cvMedia=kind;
    if(pip)pip.dataset.cvMedia=kind;
    const medium=artUrl((pip&&pip.clientWidth>1200?data.artwork?.medium?.original_url:"")||data.artwork?.medium?.url),front=artUrl(data.artwork?.front?.url),fallback=localCover(albumNode||pip||node)||front,adapted=['cd','vinyl'].includes(kind)&&!medium?fallback:'';
    // Un scan marqué « label » reste à la taille de l'étiquette du vinyle.
    const full=medium?data.artwork?.medium?.layout!=='label':kind==='cd';
    node.dataset.cvDiscLayout=full?"full":"label";
    if(node.matches(".music-vinyl-record,.music-vinyl-rotor,.pip-vinyl-rotor,.mlc-vinyl-record")){
      const image=img(node,"cv-edition-medium",medium||adapted);if(image){image.dataset.cvAdapted=String(!!adapted);
        if(medium&&fallback)image._cvFallback=()=>{node.dataset.cvDiscLayout=kind==='cd'?'full':'label';node.dataset.cvDiscImage='adapted';node.dataset.cvMediumArt='false';image.dataset.cvAdapted='true';image.dataset.cvLoaded='false';image.src=typeof API!=='undefined'?API.withTk(fallback):fallback;};}
      node.dataset.cvMediumArt=String(!!image&&image.complete&&image.naturalWidth>0);node.dataset.cvDiscImage=medium?'scan':adapted?'adapted':'none';
      let caption=node.querySelector(":scope > .cv-edition-disc-caption");
      if(!caption){caption=node.ownerDocument.createElement("span");caption.className="cv-edition-disc-caption";caption.setAttribute("aria-hidden","true");node.append(caption);}
      caption.textContent=pip||kind==="unknown"||medium||adapted?"":kind==="cd"?"CD":"VINYLE";
    }
    if(albumNode){
      if(kind==="cd")cdCase(albumNode,data);else removeCdCase(albumNode);
      const outer=albumNode.matches(".mlc-sleeve")?albumNode:albumNode.querySelector(".mlc-browser-cover,.malbum-cover"),frame=outer?.querySelector(":scope > .cv-cd-lid")||outer;
      img(frame,"cv-edition-front",front);
      albumNode.title=data.source_url?`${title(data)} · ${data.edition||"Édition répertoriée"} — ${data.provider||"MusicBrainz"}`:"Édition physique en cours d’identification";
      if(adapted)albumNode.title+=' · Pochette adaptée au disque ; scan original indisponible';
      if(albumNode.matches(".malbum")){
        const tools=editionTools(albumNode);formatControl(tools,albumNode,collection);
        let details=tools.querySelector(".cv-edition-details");
        if(data.source_url&&!details){details=albumNode.ownerDocument.createElement("button");details.type="button";details.className="cv-edition-details";tools.append(details);}
        if(details){details.hidden=!data.source_url;details.textContent=title(data)+" · Visuels de l’édition";details.onclick=e=>{e.stopPropagation();openEdition(data);};}
      }
    }else if(!pip){
      img(node.parentElement?.querySelector(".music-collection-sleeve"),"cv-edition-front",front);
    }
    if(pip){pip.querySelectorAll('.cv-edition-source').forEach(badge=>badge.remove());formatControl(pip.querySelector('#pip-appearance-panel'),node,collection);}
  }
  function clear(node){
    node.querySelectorAll(":scope > .cv-edition-medium,:scope > .cv-edition-disc-caption").forEach(n=>n.remove());
    delete node.dataset.cvMedia;delete node.dataset.cvDiscLayout;
  }
  function observe(doc){
    if(docs.has(doc))return;
    const source=document.getElementById("cv-physical-editions-style");
    if(source&&doc!==document){
      const values=getComputedStyle(document.documentElement);
      for(const key of ["--cv-cd-material","--cv-cd-hub","--cv-cd-case","--cv-cd-edge","--cv-edition-neutral-vinyl","--cv-stroke-2","--cv-text-1","--cv-text-2","--cv-scrim","--cv-surface-2","--cv-accent","--cv-bg","--cv-sp-1","--cv-sp-2","--cv-sp-3","--cv-r-pill","--cv-type-caption"]){const value=values.getPropertyValue(key);if(value)doc.documentElement.style.setProperty(key,value);}
      const link=source.cloneNode();link.href=source.href;doc.head.append(link);docs.set(doc,link);
    }else docs.set(doc,null);
  }
  function release(doc){docs.get(doc)?.remove();docs.delete(doc);}
  let statusBusy=false;
  async function showProgress(){
    const tabs=document.querySelector('.mlc-format-tabs');if(!tabs||document.hidden||statusBusy||typeof API==='undefined')return;
    statusBusy=true;
    try{const response=await fetch((API.BASE||'')+'/api/music/editions-status',{headers:API._headers?.()||{},credentials:'same-origin'});if(!response.ok)return;const data=await response.json();if(!tabs.isConnected)return;
      let line=tabs.nextElementSibling;if(!line?.classList.contains('cv-edition-progress')){line=document.createElement('p');line.className='cv-edition-progress';tabs.after(line);}
      line.textContent=`Éditions : ${Number(data.identified||0).toLocaleString('fr-FR')} identifiées sur ${Number(data.total||0).toLocaleString('fr-FR')} albums${data.vinyl!=null?' · '+Number(data.vinyl).toLocaleString('fr-FR')+' vinyles · '+Number(data.cd).toLocaleString('fr-FR')+' CD · '+Number(data.both).toLocaleString('fr-FR')+' sur les deux supports':''}${data.pending?' · Recherche progressive en arrière-plan':''}${data.unlisted?' · '+Number(data.unlisted).toLocaleString('fr-FR')+' sans édition physique répertoriée':''}`;
      line.title=data.current?'Dernière recherche : '+data.current:'';
    }catch(_){}finally{statusBusy=false;}
  }
  setInterval(showProgress,15000);document.addEventListener('visibilitychange',showProgress);setTimeout(showProgress,2000);
  document.addEventListener("cv:auth-changed",()=>{gallery?.remove();gallery=null;});
  window.CvPhysicalEditions=Object.freeze({remember:rememberRows,accept,acceptAlbum,album,type,title,formats,select,forNode,paint,clear,observe,release,artUrl,openEdition,syncTray});
})();
