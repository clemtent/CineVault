/* YouTube : nouveautés des chaînes, vidéothèque et suivi du serveur. */
(function(){
  "use strict";
  const escape=value=>String(value??"").replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
  const norm=value=>String(value||"").normalize("NFKD").replace(/[\u0300-\u036f]/g,"").toLocaleLowerCase("fr").replace(/[^\p{L}\p{N}]/gu,"");
  const number=value=>(+value||0).toLocaleString(cvI18n.loc("fr-FR"));
  const icon=name=>`<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${({download:'<path d="M12 3v12m-5-5 5 5 5-5M4 17v4h16v-4"/>',refresh:'<path d="M20 7V3l-3 3a8 8 0 1 0 3 9M20 3h-4"/>',check:'<path d="m5 12 4 4L19 6"/>',play:'<path d="m9 5 11 7-11 7Z"/>',clock:'<circle cx="12" cy="12" r="8"/><path d="M12 7v5l3 2"/>',search:'<circle cx="10" cy="10" r="6"/><path d="m15 15 5 5"/>',channel:'<rect x="3" y="5" width="18" height="15" rx="3"/><path d="m9 2 3 3 3-3m-2 9 4 2-4 2Z"/>'})[name]||''}</svg>`;
  let options,root,tools,grid,channels=[],latest=[],videos=[],query="",page=0,tab="latest",sort="recent",availability="all",channel="",timer=0,seq=0,account="",service=null,error="",refreshing=false;
  const visible=()=>root?.classList.contains("active")&&!document.hidden;
  const date=stamp=>stamp?new Date(stamp*1000).toLocaleDateString(cvI18n.loc("fr-FR"),{day:"numeric",month:"short",year:"numeric"}):"";
  const duration=seconds=>{const s=Math.floor(+seconds||0);return s?`${Math.floor(s/3600)?Math.floor(s/3600)+":"+String(Math.floor(s/60)%60).padStart(2,"0"):Math.floor(s/60)}:${String(s%60).padStart(2,"0")}`:"";};
  const avatar=ch=>`<span class="ytx-avatar" aria-hidden="true"><span>${escape((ch.name||"?").trim().slice(0,2).toUpperCase())}</span>${ch.avatar?`<img src="${escape(ch.avatar)}" alt="" loading="lazy" decoding="async" referrerpolicy="no-referrer">`:""}</span>`;
  function bindImages(container){container.querySelectorAll(".ytx-avatar img").forEach(img=>{img.onerror=()=>img.remove();});}
  function channelFor(video){return channels.find(ch=>video.channel_id&&ch.channel_id===video.channel_id||norm(ch.folder||ch.name)===norm(video.channel))||{key:"local:"+(video.channel||"autres"),name:video.channel||tr("Autres"),avatar:"",local:true};}
  function allChannels(){const found=new Map(channels.map(ch=>[ch.key,{...ch,files:[]}]));for(const video of videos){const ch=channelFor(video);if(!found.has(ch.key))found.set(ch.key,{...ch,files:[]});found.get(ch.key).files.push(video);}return [...found.values()].sort((a,b)=>a.name.localeCompare(b.name,"fr"));}
  function mount(config){
    options=config;root=document.getElementById("view-youtube");grid=document.getElementById("yt-grid");if(!root||!grid)return;
    if(account!==String(config.account||"")){account=String(config.account||"");channels=[];latest=[];service=null;channel="";page=0;error="";seq++;}
    root.classList.add("ytx-page");
    if(!root.querySelector(".ytx-tools")){
      tools=document.createElement("section");tools.className="ytx-tools";tools.setAttribute("aria-label","Explorer les vidéos");
      tools.innerHTML=`<div class="ytx-nav"><div class="ytx-tabs" role="group" aria-label="Afficher"><button type="button" data-ytx-tab="latest" aria-pressed="true">${icon("clock")}Nouveautés</button><button type="button" data-ytx-tab="library" aria-pressed="false">${icon("play")}Ma vidéothèque</button><button type="button" data-ytx-tab="channels" aria-pressed="false">${icon("channel")}Mes chaînes</button></div><button type="button" class="cv-btn cv-btn--secondary ytx-refresh" aria-label="Actualiser YouTube">${icon("refresh")}<span>Actualiser</span></button></div><div class="ytx-filters"><label class="ytx-search">${icon("search")}<input type="search" placeholder="Une vidéo, une chaîne…" aria-label="Rechercher dans les vidéos et les chaînes" autocomplete="off"></label><div class="ytx-sorts" role="group" aria-label="Trier les vidéos"><button type="button" data-ytx-sort="recent" aria-pressed="true">Récentes</button><button type="button" data-ytx-sort="added" aria-pressed="false">Ajouts récents</button><button type="button" data-ytx-sort="title" aria-pressed="false">Titre A–Z</button></div></div><div class="ytx-channel-filters" role="group" aria-label="Choisir une chaîne"></div><div class="ytx-follow"><span class="ytx-follow-icon">${icon("refresh")}</span><span class="ytx-follow-copy"><strong>Ta veille YouTube</strong><small class="ytx-watch-status" role="status">Préparation des chaînes…</small></span><button type="button" class="ytx-watch-toggle" aria-pressed="false" disabled><span></span><b>Suivi automatique</b></button></div><div class="ytx-availability" role="group" aria-label="Disponibilité"><button type="button" data-ytx-available="all" aria-pressed="true">Tout</button><button type="button" data-ytx-available="missing" aria-pressed="false">À télécharger</button><button type="button" data-ytx-available="have" aria-pressed="false">Sur le serveur</button><span class="ytx-result-count" role="status"></span></div>`;
      document.getElementById("yt-dl").before(tools);
      tools.addEventListener("click",handleTools);tools.querySelector("input").addEventListener("input",event=>options.query(event.target.value));
      grid.addEventListener("click",handleGrid);
      grid.addEventListener("submit",async event=>{const form=event.target.closest(".ytx-channel-resolve");if(!form)return;event.preventDefault();const button=form.querySelector("button");button.disabled=true;try{await options.request("/api/youtube/follow",{key:form.dataset.key,channel:form.querySelector("input").value});await refresh();}catch(e){notify(e.message);button.disabled=false;}});
      const picker=document.getElementById("yt-dl-count");picker.value="5";picker.hidden=true;
      const pills=document.createElement("span");pills.className="ytx-count-options";pills.setAttribute("role","group");pills.setAttribute("aria-label","Nombre de dernières vidéos");
      pills.innerHTML=[1,3,5,10].map(n=>`<button type="button" data-count="${n}" aria-pressed="${n===5}">${n===1?tr("La dernière"):tr("{n} dernières",{n})}</button>`).join("");picker.after(pills);
      pills.onclick=event=>{const button=event.target.closest("button");if(!button)return;event.preventDefault();picker.value=button.dataset.count;pills.querySelectorAll("button").forEach(b=>b.setAttribute("aria-pressed",String(b===button)));};
      document.getElementById("yt-dl").querySelector(".yt-dl__note").textContent="Colle un lien ou cherche une vidéo. Pour une chaîne, choisis les cinq dernières sorties puis retrouve ses nouveautés ici. Téléchargement en qualité maximale disponible, rangé automatiquement.";
      document.addEventListener("visibilitychange",()=>{clearTimeout(timer);if(visible())options.reload();});
    }else tools=root.querySelector(".ytx-tools");
    refresh();
  }
  function schedule(){clearTimeout(timer);if(visible())timer=setTimeout(()=>options.reload(),service?.checking||service?.pending?15000:60000);}
  async function refresh(){
    clearTimeout(timer);const request=++seq;refreshing=true;tools?.querySelector(".ytx-refresh")?.setAttribute("aria-busy","true");
    try{const data=await options.request("/api/youtube/library");if(request!==seq)return;service=data;channels=data.channels||[];latest=data.latest||[];error="";}
    catch(e){if(request!==seq)return;error=String(e.message||e);service=null;}
    finally{if(request===seq){refreshing=false;tools?.querySelector(".ytx-refresh")?.removeAttribute("aria-busy");render();schedule();}}
  }
  function render(list,q){
    if(list)videos=list;if(q!==undefined){if(query!==q)page=0;query=q;}if(!tools||!grid)return;
    const search=tools.querySelector("input");if(search.value!==query)search.value=query;
    const groups=allChannels(),selected=groups.find(ch=>ch.key===channel);if(channel&&!selected)channel="";
    document.getElementById("yt-count").textContent=`${trn(videos.length,"{n} vidéo sur le serveur","{n} vidéos sur le serveur",{n:number(videos.length)})} · ${trn(groups.length,"{n} chaîne","{n} chaînes",{n:number(groups.length)})}`;
    tools.querySelectorAll("[data-ytx-tab]").forEach(b=>b.setAttribute("aria-pressed",String(b.dataset.ytxTab===tab)));
    tools.querySelectorAll("[data-ytx-sort]").forEach(b=>b.setAttribute("aria-pressed",String(b.dataset.ytxSort===sort)));
    tools.querySelectorAll("[data-ytx-available]").forEach(b=>b.setAttribute("aria-pressed",String(b.dataset.ytxAvailable===availability)));
    tools.querySelector(".ytx-availability").hidden=tab==="channels";
    tools.querySelectorAll("[data-ytx-available]").forEach(button=>button.hidden=tab!=="latest");
    const filter=tools.querySelector(".ytx-channel-filters"),filterScroll=filter.scrollLeft,focusKey=filter.contains(document.activeElement)?document.activeElement.closest("button")?.dataset.ytxChannel:null;
    filter.innerHTML=`<button type="button" class="ytx-channel-chip" data-ytx-channel="" aria-pressed="${!channel}">Toutes les chaînes <small>${number(groups.length)}</small></button>`+groups.map(ch=>`<button type="button" class="ytx-channel-chip" data-ytx-channel="${escape(ch.key)}" aria-pressed="${ch.key===channel}">${avatar(ch)}<span data-no-tr>${escape(ch.name)}</span></button>`).join("");
    if(focusKey!==undefined&&focusKey!==null)[...filter.querySelectorAll("button")].find(b=>b.dataset.ytxChannel===focusKey)?.focus({preventScroll:true});
    filter.scrollLeft=filterScroll;
    const status=tools.querySelector(".ytx-watch-status"),toggle=tools.querySelector(".ytx-watch-toggle");toggle.disabled=!service?.can_manage;toggle.setAttribute("aria-pressed",String(!!service?.enabled));
    let sessionButton=tools.querySelector(".ytx-session-button");
    if(service?.can_manage&&!sessionButton){sessionButton=document.createElement("button");sessionButton.type="button";sessionButton.className="cv-btn cv-btn--secondary ytx-session-button";sessionButton.textContent="Session YouTube";sessionButton.onclick=()=>window.CvYoutubeSession?.open();tools.querySelector(".ytx-refresh").before(sessionButton);}
    if(sessionButton)sessionButton.hidden=!service?.can_manage;
    status.textContent=error?(/404|not found/i.test(error)?tr("Le suivi des chaînes sera disponible après le redémarrage du serveur."):tr("Suivi momentanément indisponible · ta vidéothèque reste accessible.")):service?.checking?tr("Vérification de {name}…",{name:service.checking}):service?.enabled?tr("5 dernières vidéos à l’ajout · nouveautés vérifiées toutes les {n} min",{n:service.interval_minutes||30})+(service.pending?tr(" · {n} en préparation",{n:number(service.pending)}):""):tr("Téléchargements automatiques en pause");
    tools.querySelector(".ytx-follow").classList.toggle("is-enabled",!!service?.enabled);
    const words=String(query).trim().split(/\s+/).map(norm).filter(Boolean),matches=item=>!words.length||words.every(w=>norm(item.title+" "+item.channel).includes(w));
    let records;
    if(tab==="channels"){records=groups.filter(ch=>(!channel||ch.key===channel)&&(!query||norm(ch.name).includes(norm(query))));const newest=ch=>Math.max(0,...ch.files.map(v=>sort==="recent"?v.published_at||v.modified||0:v.modified||0));records.sort((a,b)=>sort==="title"?a.name.localeCompare(b.name,"fr"):newest(b)-newest(a)||a.name.localeCompare(b.name,"fr"));}
    else{
      const localIds=new Map(videos.map(v=>[v.yt_id||v.file_path,v])),entries=new Map();
      videos.forEach(v=>{const ch=channelFor(v);entries.set(v.yt_id||v.file_path,{key:v.yt_id||v.file_path,video:v,channel:ch.name,channelKey:ch.key,title:options.title?.(v)||v.title,published:v.published_at||0,added:v.modified||0,have:true});});
      if(tab==="latest")latest.forEach((v,index)=>{const ch=groups.find(c=>c.key===v.channel_key)||{name:tr("Chaîne"),key:v.channel_key},local=localIds.get(v.id);entries.set(v.id,{...v,key:v.id,video:local,channel:ch.name,channelKey:ch.key,have:!!local,title:v.title,published:v.published||local?.published_at||0,discovered:(v.discovered_at||0)-index/1000,added:local?.modified||0});});
      records=[...entries.values()].filter(item=>(!channel||item.channelKey===channel)&&matches(item)&&(availability!=="missing"||!item.have)&&(availability!=="have"||item.have));
      records.sort((a,b)=>sort==="title"?a.title.localeCompare(b.title,"fr"):sort==="added"?(b.added||b.published||b.discovered)-(a.added||a.published||a.discovered):(b.published||b.discovered||b.added)-(a.published||a.discovered||a.added));
    }
    const pages=Math.max(1,Math.ceil(records.length/24));page=Math.max(0,Math.min(page,pages-1));
    tools.querySelector(".ytx-result-count").textContent=tab==="channels"?trn(records.length,"{n} chaîne","{n} chaînes",{n:number(records.length)}):trn(records.length,"{n} vidéo","{n} vidéos",{n:number(records.length)});
    const signature=JSON.stringify([tab,page,pages,records.length,query,sort,availability,records.slice(page*24,(page+1)*24)]);
    if(grid._cvLiveSignature===signature)return;
    grid._cvLiveSignature=signature;
    const finishLive=window.CvLiveDom?.capture(grid);
    grid.className="yt-grid "+(tab==="channels"?"ytx-channels-grid":"ytx-videos-grid");grid.replaceChildren();
    if(!records.length){grid.innerHTML=`<div class="ytx-empty">${icon(tab==="channels"?"channel":"search")}<h2>${query?"Aucun résultat":"Aucune vidéo dans cette sélection"}</h2><p>${availability==="missing"?"Les nouvelles vidéos à télécharger apparaîtront ici après la vérification des chaînes.":"Essaie une autre recherche ou ajoute une chaîne avec son nom, son @pseudo ou son lien."}</p><button type="button" class="cv-btn cv-btn--secondary" data-ytx-add>Ajouter des vidéos</button></div>`;}
    for(const item of records.slice(page*24,(page+1)*24)){
      if(tab==="channels")grid.append(channelCard(item));
      else if(item.video){const card=options.card(item.video);card.classList.add("ytx-local-card");const creator=document.createElement("span"),ch=channelFor(item.video);creator.className="ytx-local-creator";creator.innerHTML=avatar(ch)+`<span data-no-tr>${escape(ch.name)}</span>`;card.querySelector(".yt-card-meta")?.before(creator);grid.append(card);}
      else grid.append(remoteCard(item));
    }
    const previous=root.querySelector(".ytx-pagination");previous?.remove();if(pages>1){const nav=document.createElement("nav");nav.className="ytx-pagination";nav.setAttribute("aria-label","Pages de vidéos");nav.innerHTML=`<button type="button" class="cv-btn cv-btn--secondary" data-ytx-page="-1"${page?"":" disabled"}>← Précédent</button><span>Page ${number(page+1)} / ${number(pages)}</span><button type="button" class="cv-btn cv-btn--secondary" data-ytx-page="1"${page<pages-1?"":" disabled"}>Suivant →</button>`;nav.onclick=event=>{const button=event.target.closest("[data-ytx-page]");if(!button)return;page+=+button.dataset.ytxPage;render();tools.scrollIntoView({block:"start",behavior:"instant"});};grid.after(nav);}
    bindImages(root);
    finishLive?.();
  }
  function channelCard(ch){
    const node=document.createElement("article");node.className="ytx-channel-card";node.dataset.channelKey=ch.key;
    const fresh=latest.filter(v=>v.channel_key===ch.key),shots=ch.files.slice(0,3).map(v=>`<img src="${escape(API.youtubeThumbUrl(v.file_path))}" loading="lazy" alt="">`).join("");
    node.innerHTML=`<div class="ytx-channel-art">${shots||icon("channel")}</div><div class="ytx-channel-profile">${avatar(ch)}<div><h2 data-no-tr>${escape(ch.name)}</h2><p>${trn(ch.files.length,"{n} vidéo sur le serveur","{n} vidéos sur le serveur",{n:number(ch.files.length)})}${fresh.length?tr(" · {n} récentes",{n:number(fresh.length)}):""}</p></div></div><p class="ytx-channel-state">${escape(ch.error||(!ch.local&&!ch.ready?tr("Identification de la chaîne en cours…"):ch.last_check?tr("Vérifiée le {date}",{date:date(ch.last_check)}):tr("Dernières vidéos et photo en préparation")))}</p><div class="ytx-channel-actions"><button type="button" class="cv-btn cv-btn--secondary" data-ytx-channel="${escape(ch.key)}">Voir les vidéos</button><button type="button" class="cv-btn cv-btn--accent" data-ytx-five="${escape(ch.key)}">${icon("download")}5 dernières</button></div>${!ch.local&&service?.can_manage?`<button type="button" class="ytx-channel-follow" data-ytx-follow="${escape(ch.key)}" aria-pressed="${ch.enabled}">${icon(ch.enabled?"check":"refresh")}${ch.enabled?"Chaîne suivie · automatique":"Reprendre le suivi"}</button>`:""}`;
    if(ch.error&&service?.can_manage){const form=document.createElement("form");form.className="ytx-channel-resolve";form.dataset.key=ch.key;form.innerHTML='<label>Associer la bonne chaîne<input type="text" placeholder="@pseudo ou lien de chaîne" aria-label="Lien exact de la chaîne" required minlength="2"></label><button type="submit" class="cv-btn cv-btn--secondary">Associer</button>';node.append(form);}
    return node;
  }
  function remoteCard(item){
    const node=document.createElement("article");node.className="ytx-remote-card";node.dataset.ytId=item.id;
    const busy=["queued","pending"].includes(item.state),ch=channels.find(c=>c.key===item.channelKey)||{name:item.channel};
    node.innerHTML=`<div class="ytx-remote-art"><img src="https://i.ytimg.com/vi/${encodeURIComponent(item.id)}/hqdefault.jpg" alt="" loading="lazy" referrerpolicy="no-referrer">${item.duration?`<span>${duration(item.duration)}</span>`:""}<b>${busy?"En préparation":"Nouveauté"}</b></div><div class="ytx-remote-info">${avatar(ch)}<div><h3 data-no-tr>${escape(item.title)}</h3><p>${escape(item.channel)}${item.published?" · "+date(item.published):""}</p></div></div><button type="button" class="cv-btn cv-btn--secondary" data-ytx-download="${escape(item.id)}"${busy?" disabled":""}>${icon(busy?"clock":"download")}${busy?"En file de téléchargement":"Télécharger en qualité max"}</button>`;
    return node;
  }
  async function handleTools(event){
    const button=event.target.closest("button");if(!button)return;
    if(button.dataset.ytxTab){tab=button.dataset.ytxTab;if(tab==="library")availability="all";page=0;render();}
    else if(button.dataset.ytxSort){sort=button.dataset.ytxSort;page=0;render();}
    else if(button.hasAttribute("data-ytx-available")){availability=button.dataset.ytxAvailable;page=0;render();}
    else if(button.hasAttribute("data-ytx-channel")){channel=button.dataset.ytxChannel;page=0;render();}
    else if(button.classList.contains("ytx-watch-toggle")){button.disabled=true;try{await options.request("/api/youtube/watch",{enabled:!service.enabled});await refresh();}catch(e){notify(e.message);button.disabled=false;}}
    else if(button.classList.contains("ytx-refresh")){if(refreshing)return;button.disabled=true;try{if(service?.can_manage)await options.request("/api/youtube/refresh",{});await options.reload();await refresh();}catch(e){notify(e.message);}finally{button.disabled=false;}}
  }
  async function handleGrid(event){
    const button=event.target.closest("button");if(!button)return;
    if(button.hasAttribute("data-ytx-add")){openAdd();return;}
    if(button.hasAttribute("data-ytx-channel")){channel=button.dataset.ytxChannel;tab="latest";page=0;render();tools.scrollIntoView({block:"start",behavior:"instant"});return;}
    if(button.dataset.ytxDownload){const item=latest.find(v=>v.id===button.dataset.ytxDownload);if(!item)return;button.disabled=true;const result=await options.download([{url:"https://www.youtube.com/watch?v="+item.id,title:item.title,channel:channels.find(c=>c.key===item.channel_key)?.name||""}]);if(result?.ok){item.state="queued";render();}else button.disabled=false;return;}
    if(button.dataset.ytxFive){const ch=allChannels().find(c=>c.key===button.dataset.ytxFive);if(!ch)return;button.disabled=true;try{if(service&&!ch.local){const result=await options.request("/api/youtube/channels/"+encodeURIComponent(ch.key)+"/download",{});notify(result.checking?tr("Vérification de la chaîne lancée"):tr("{n} vidéo(s) ajoutée(s) à la file",{n:result.jobs?.length||0}));}else{await options.request("/api/youtube/channel-latest",{channel:ch.url||ch.name,count:5,follow:true});notify("Les cinq dernières vidéos ont été demandées");}options.poll();await refresh();}catch(e){notify(e.message);}finally{button.disabled=false;}return;}
    if(button.dataset.ytxFollow){const ch=channels.find(c=>c.key===button.dataset.ytxFollow);button.disabled=true;try{await options.request("/api/youtube/watch",{key:ch.key,enabled:!ch.enabled});await refresh();}catch(e){notify(e.message);button.disabled=false;}}
  }
  function notify(message){if(typeof toast==="function")toast(String(message));}
  function openAdd(){const box=document.getElementById("yt-dl");box.hidden=false;document.getElementById("yt-dl-open").setAttribute("aria-expanded","true");box.scrollIntoView({block:"center",behavior:"instant"});document.getElementById("yt-dl-input").focus({preventScroll:true});}
  window.CvYoutubeLibrary=Object.freeze({mount,render,onView(view){clearTimeout(timer);if(view==="youtube"&&options)schedule();}});
})();
