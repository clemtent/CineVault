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
  const title=value=>type(value)==="vinyl"?tr("Vinyle"):type(value)==="cd"?"CD":tr("Édition à identifier");
  const escape=v=>String(v||"").replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
  let gallery;
  function openEdition(data){
    gallery?.remove();gallery=document.createElement("dialog");gallery.className="cv-edition-gallery";gallery.setAttribute("aria-label",tr("Visuels de l’édition"));
    const roles={front:tr("Pochette"),back:tr("Dos"),medium:tr("Disque"),liner:tr("Sous-pochette"),spine:tr("Tranche")},images=Object.entries(roles).filter(([key])=>artUrl(data.artwork?.[key]?.url));
    gallery.innerHTML=`<button type="button" class="cv-edition-gallery-close" aria-label="${tr("Fermer")}">×</button><small>${escape(title(data))} · ${tr("ÉDITION RÉPERTORIÉE")}</small><h2 data-no-tr>${escape(data.album||tr("Visuels de l’édition"))}</h2><p data-no-tr>${escape(data.artist||"")}<br>${escape(data.edition||"")}</p><div class="cv-edition-gallery-grid">${images.map(([key,label])=>{const a=data.artwork[key],url=API.withTk(artUrl(a.original_url)||artUrl(a.url));return `<figure><a href="${escape(url)}" target="_blank" rel="noopener noreferrer"><img src="${escape(API.withTk(artUrl(a.url)))}" alt="${escape(label)}" loading="lazy"></a><figcaption>${label}${a.width?` · ${a.width} × ${a.height}`:""}<a href="${escape(url)}" target="_blank" rel="noopener noreferrer">${tr("Ouvrir l’original ↗")}</a></figcaption></figure>`;}).join("")}</div>${!images.length?`<p data-cv-scan-note>${tr("Les scans de cette édition ne sont pas disponibles dans les sources consultées. La pochette locale et un support neutre sont conservés.")}</p>`:!data.artwork.medium?`<p data-cv-scan-note>${tr("Le scan du disque n’est pas disponible pour cette édition.")}</p>`:""}<p>${tr("Une édition candidate correspondante est affichée ; elle n’identifie pas un exemplaire physique que tu posséderais.")}</p>${/^https:\/\/(?:www\.)?(?:musicbrainz\.org|discogs\.com)\/release\//.test(data.source_url||"")?`<a class="cv-edition-gallery-provenance" href="${escape(data.source_url)}" target="_blank" rel="noopener noreferrer">${tr("Voir l’édition sur {source} ↗",{source:/discogs/.test(data.source_url)?"Discogs":"MusicBrainz"})}</a>`:""}`;
    // The scan notes are marked, never matched by their (translated) text.
    if(!data.artwork?.medium){for(const paragraph of gallery.querySelectorAll('p[data-cv-scan-note]'))paragraph.textContent=type(data)==='cd'?tr('Le scan original du disque est indisponible. La pochette de l’album est adaptée au disque dans le lecteur ; ce visuel adapté est signalé dans la bibliothèque.'):tr('Le scan original de ce vinyle est indisponible. La pochette de l’album est utilisée sur l’étiquette centrale du disque noir. Ce repli ne représente pas le véritable pressage.');}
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
  const discAlignments=new Map();
  // Le scan peut être rectangulaire ou décalé. On cherche le cercle du moyeu,
  // puis le bord du disque, sur une miniature de 192 px, jamais sur l'original.
  function discGeometry(image){
    const nw=image.naturalWidth,nh=image.naturalHeight;
    if(Math.min(nw,nh)<120||Math.max(nw,nh)/Math.min(nw,nh)>1.35)return null;
    const scale=192/Math.max(nw,nh),w=Math.round(nw*scale),h=Math.round(nh*scale),side=Math.min(w,h);
    const canvas=image.ownerDocument.createElement('canvas');canvas.width=w;canvas.height=h;
    const ctx=canvas.getContext('2d',{willReadFrequently:true});if(!ctx)return null;
    ctx.drawImage(image,0,0,w,h);
    const pixels=ctx.getImageData(0,0,w,h).data,gray=new Float32Array(w*h);
    for(let i=0;i<gray.length;i++){const a=pixels[i*4+3]/255;gray[i]=((pixels[i*4]*3+pixels[i*4+1]*6+pixels[i*4+2])/10)*a+255*(1-a);}
    const lum=(x,y)=>{const ix=Math.floor(x),iy=Math.floor(y);if(ix<0||iy<0||ix>=w-1||iy>=h-1)return 255;
      const dx=x-ix,dy=y-iy,i=iy*w+ix;return gray[i]*(1-dx)*(1-dy)+gray[i+1]*dx*(1-dy)+gray[i+w]*(1-dx)*dy+gray[i+w+1]*dx*dy;};
    const angles=Array.from({length:24},(_,i)=>[Math.cos(i*Math.PI/12),Math.sin(i*Math.PI/12)]);
    const edge=(x,y,r,c,s)=>{const mid=lum(x+c*r,y+s*r);return Math.max(Math.abs(mid-lum(x+c*(r-1.25),y+s*(r-1.25))),Math.abs(mid-lum(x+c*(r+1.25),y+s*(r+1.25))));};
    function score(x,y,r){let sum=0,hits=0;for(const [c,s]of angles){const value=edge(x,y,r,c,s);sum+=value;if(value>14)hits++;}return {x,y,r,score:sum/24,hits};}
    let best={score:0};
    const reach=Math.ceil(side*.06),minR=Math.max(5,Math.round(side*.028)),maxR=Math.round(side*.115);
    for(let x=Math.round(w/2)-reach;x<=w/2+reach;x+=2)for(let y=Math.round(h/2)-reach;y<=h/2+reach;y+=2)for(let r=minR;r<=maxR;r++){
      const found=score(x,y,r);if(found.hits>=20&&found.score>best.score)best=found;
    }
    if(best.score<24)return null; // Pas de moyeu circulaire sûr : aucun recadrage arbitraire.
    const coarse=best;
    for(let x=coarse.x-1.5;x<=coarse.x+1.5;x+=.5)for(let y=coarse.y-1.5;y<=coarse.y+1.5;y+=.5)for(let r=coarse.r-1.5;r<=coarse.r+1.5;r+=.5){
      const found=score(x,y,r);if(found.hits>=20&&found.score>best.score)best=found;
    }
    const fine=best;
    for(let x=fine.x-.5;x<=fine.x+.5;x+=.25)for(let y=fine.y-.5;y<=fine.y+.5;y+=.25)for(let r=fine.r-.5;r<=fine.r+.5;r+=.25){
      const found=score(x,y,r);if(found.hits>=20&&found.score>best.score)best=found;
    }
    const radii=[];
    for(const [c,s]of angles){let radius=0,strength=12;
      for(let r=side*.38;r<=side*.54;r+=.5){const value=edge(best.x,best.y,r,c,s);if(value>strength){strength=value;radius=r;}}
      if(radius)radii.push(radius);
    }
    if(radii.length<18)return null;
    radii.sort((a,b)=>a-b);const radius=radii[Math.floor(radii.length/2)];
    if(radii.filter(r=>Math.abs(r-radius)<side*.025).length<18)return null;
    return {x:best.x/w,y:best.y/h,radius:radius/side,width:w/(2*radius),height:h/(2*radius),left:.5-best.x/(2*radius),top:.5-best.y/(2*radius)};
  }
  function alignDiscImage(image){
    const host=image.parentElement;
    if(!image.matches('.cv-edition-medium')||!host?.matches('.pip-vinyl-rotor')||host.dataset.cvMedia!=='cd'||host.dataset.cvDiscLayout!=='full'||image.dataset.cvAdapted==='true'){delete image.dataset.cvDiscAligned;return;}
    const key=image.currentSrc||image.src;
    let geometry=discAlignments.get(key);
    if(!discAlignments.has(key)){
      try{geometry=discGeometry(image);}catch(_){geometry=null;}
      if(discAlignments.size>=96)discAlignments.delete(discAlignments.keys().next().value);
      discAlignments.set(key,geometry);
    }
    if(!geometry)return;
    for(const name of ['width','height','left','top'])image.style.setProperty('--cv-disc-'+name,(geometry[name]*100).toFixed(4)+'%');
    image.dataset.cvDiscAligned='true';
  }
  function img(host,cls,src){
    let image=host?.querySelector(":scope > ."+cls);
    if(!host)return;
    if(!src){image?.remove();return;}
    if(!image){image=host.ownerDocument.createElement("img");image.className=cls;image.alt="";image.decoding="async";image.loading="eager";image.dataset.cvLoaded='false';
      image.onload=()=>{alignDiscImage(image);image.dataset.cvLoaded='true';if(cls==='cv-edition-medium')host.dataset.cvMediumArt='true';};
      image.onerror=()=>{delete image.dataset.cvDiscAligned;if(image._cvFallback){const fallback=image._cvFallback;image._cvFallback=null;fallback();}else{if(cls==='cv-edition-medium')host.dataset.cvMediumArt='false';image.remove();}};host.append(image);}
    const url=typeof API!=="undefined"?API.withTk(src):src;
    if(image.getAttribute("src")!==url){image._cvFallback=null;delete image.dataset.cvDiscAligned;image.dataset.cvLoaded='false';image.src=url;}
    return image;
  }
  function editionTools(node){return node.closest('.music-album-panorama')?.querySelector('.music-album-edition-tools')||node;}
  function toggleCase(node){
    const open=node.dataset.cvCaseOpen!=="true";node.dataset.cvCaseOpen=String(open);
    const button=editionTools(node).querySelector(".cv-cd-toggle");if(button){button.setAttribute("aria-pressed",String(open));button.textContent=open?tr("Fermer le boîtier"):tr("Ouvrir le boîtier");}
    syncTray(node.closest(".mlc-tray"));
  }
  function formatControl(host,node,value){
    if(!host)return;
    let control=host.querySelector(':scope > .cv-edition-format-switch');
    const supported=formats(value),forced=node.closest('[data-cv-format]')?.dataset.cvFormat||value?.selected_format;
    if(supported.length<2||['vinyl','cd'].includes(forced)){control?.remove();return;}
    if(!control){control=host.ownerDocument.createElement('div');control.className='cv-edition-format-switch';control.setAttribute('role','group');control.setAttribute('aria-label',tr('Support de cet album'));if(host.id==='pip-appearance-panel')host.append(control);else host.prepend(control);}
    const selected=type(forNode(node,value));
    for(const kind of supported){let button=control.querySelector(`[data-cv-format-choice="${kind}"]`);if(!button){button=host.ownerDocument.createElement('button');button.type='button';button.dataset.cvFormatChoice=kind;button.textContent=kind==='cd'?'CD':tr('Vinyle');control.append(button);}
      button.setAttribute('aria-pressed',String(selected===kind));button.onkeydown=e=>{if([' ','Enter'].includes(e.key))e.stopPropagation();};button.onclick=e=>{e.preventDefault();e.stopPropagation();choices.set(choiceKey(value),kind);window.CvVinylAppearance?.refresh();};}
  }
  function syncTray(tray){
    if(!tray)return;
    const selected=tray.querySelector('.mlc-browser-album[data-selected="true"]'),actions=tray.querySelector(".mlc-browser-actions");
    const physical=selected&&album(selected);if(physical){formatControl(actions,selected,physical);const value=forNode(selected,physical),source=tray.querySelector('.mlc-edition-source');if(source){source.textContent=title(value)+(value.source_url?' · '+tr('Voir l’édition ↗'):'');if(value.source_url)source.href=value.source_url;else source.removeAttribute('href');}}
    let button=actions?.querySelector(".cv-cd-toggle");
    if(selected?.dataset.cvMedia==="cd"&&!button){button=tray.ownerDocument.createElement("button");button.type="button";button.className="cv-btn cv-btn--secondary cv-cd-toggle";actions?.prepend(button);}
    if(button){const cd=selected?.dataset.cvMedia==="cd",open=selected?.dataset.cvCaseOpen==="true";button.hidden=!cd;button.setAttribute("aria-pressed",String(open));button.textContent=open?tr("Fermer le boîtier"):tr("Ouvrir le boîtier");button.onclick=e=>{e.stopPropagation();if(cd)toggleCase(selected);};}
    let note=tray.querySelector('.cv-cd-art-note');const adapted=selected?.querySelector('.mlc-vinyl-record')?.dataset.cvDiscImage==='adapted';
    if(adapted&&!note){note=tray.ownerDocument.createElement('p');note.className='cv-cd-art-note';tray.querySelector('.mlc-browser-info')?.append(note);}
    if(note){note.hidden=!adapted;note.textContent=tr('Pochette adaptée au disque · scan original indisponible');}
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
      const tools=editionTools(node);let button=tools.querySelector(".cv-cd-toggle");if(!button){button=doc.createElement("button");button.type="button";button.className="cv-cd-toggle";button.setAttribute("aria-pressed","false");button.textContent=tr("Ouvrir le boîtier");button.onclick=e=>{e.stopPropagation();toggleCase(node);};button.onkeydown=e=>{if([" ","Enter"].includes(e.key))e.stopPropagation();};tools.append(button);}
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
        if(image.complete&&image.naturalWidth>0)alignDiscImage(image);
        if(medium&&fallback)image._cvFallback=()=>{node.dataset.cvDiscLayout=kind==='cd'?'full':'label';node.dataset.cvDiscImage='adapted';node.dataset.cvMediumArt='false';image.dataset.cvAdapted='true';image.dataset.cvLoaded='false';image.src=typeof API!=='undefined'?API.withTk(fallback):fallback;};}
      node.dataset.cvMediumArt=String(!!image&&image.complete&&image.naturalWidth>0);node.dataset.cvDiscImage=medium?'scan':adapted?'adapted':'none';
      let caption=node.querySelector(":scope > .cv-edition-disc-caption");
      if(!caption){caption=node.ownerDocument.createElement("span");caption.className="cv-edition-disc-caption";caption.setAttribute("aria-hidden","true");node.append(caption);}
      caption.textContent=pip||kind==="unknown"||medium||adapted?"":kind==="cd"?"CD":tr("VINYLE");
    }
    if(albumNode){
      if(kind==="cd")cdCase(albumNode,data);else removeCdCase(albumNode);
      const outer=albumNode.matches(".mlc-sleeve")?albumNode:albumNode.querySelector(".mlc-browser-cover,.malbum-cover"),frame=outer?.querySelector(":scope > .cv-cd-lid")||outer;
      img(frame,"cv-edition-front",front);
      albumNode.title=data.source_url?`${title(data)} · ${data.edition||tr("Édition répertoriée")} — ${data.provider||"MusicBrainz"}`:tr("Édition physique en cours d’identification");
      if(adapted)albumNode.title+=' · '+tr('Pochette adaptée au disque ; scan original indisponible');
      if(albumNode.matches(".malbum")){
        const tools=editionTools(albumNode);formatControl(tools,albumNode,collection);
        let details=tools.querySelector(".cv-edition-details");
        if(data.source_url&&!details){details=albumNode.ownerDocument.createElement("button");details.type="button";details.className="cv-edition-details";tools.append(details);}
        if(details){details.hidden=!data.source_url;details.textContent=title(data)+" · "+tr("Visuels de l’édition");details.onclick=e=>{e.stopPropagation();openEdition(data);};}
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
      const num=value=>Number(value).toLocaleString(cvI18n.loc('fr-FR'));
      line.textContent=tr('Éditions : {identified} identifiées sur {total} albums',{identified:num(data.identified||0),total:num(data.total||0)})+(data.vinyl!=null?' · '+tr('{vinyl} vinyles · {cd} CD · {both} sur les deux supports',{vinyl:num(data.vinyl),cd:num(data.cd),both:num(data.both)}):'')+(data.pending?' · '+tr('Recherche progressive en arrière-plan'):'')+(data.unlisted?' · '+tr('{n} sans édition physique répertoriée',{n:num(data.unlisted)}):'');
      line.title=data.current?tr('Dernière recherche : {current}',{current:data.current}):'';
    }catch(_){}finally{statusBusy=false;}
  }
  setInterval(showProgress,15000);document.addEventListener('visibilitychange',showProgress);setTimeout(showProgress,2000);
  document.addEventListener("cv:auth-changed",()=>{gallery?.remove();gallery=null;});
  window.CvPhysicalEditions=Object.freeze({remember:rememberRows,accept,acceptAlbum,album,type,title,formats,select,forNode,paint,clear,observe,release,artUrl,openEdition,syncTray,discGeometry});
})();
