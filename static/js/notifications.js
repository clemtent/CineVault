/* Cloche personnelle, avec les mises à jour locales dans l'application Windows. */
(() => {
  "use strict";
  const E = value => String(value ?? "").replace(/[&<>"']/g, c => ({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
  const icons = {
    close:'<path d="m6 6 12 12M6 18 18 6"/>',
    trash:'<path d="M3 6h18M9 6V3h6v3M5 6l1 15h12l1-15M10 10v7m4-7v7"/>',
    check:'<path d="m5 12 4 4L19 6"/>',
    play:'<path d="m9 5 11 7-11 7z"/>',
    bell:'<path d="M18 8a6 6 0 0 0-12 0c0 7-3 7-3 9h18c0-2-3-2-3-9M10 21h4"/>',
    update:'<rect x="3" y="4" width="18" height="13" rx="2"/><path d="M8 21h8m-4-14v6m-2-2 2 2 2-2"/>',
    info:'<circle cx="12" cy="12" r="9"/><path d="M12 11v6m0-10v1"/>',
    music:'<path d="M9 18V5l11-2v13M9 8l11-2"/><ellipse cx="6" cy="18" rx="3" ry="3"/><ellipse cx="17" cy="16" rx="3" ry="3"/>'
  };
  const icon = name => `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${icons[name] || icons.info}</svg>`;
  const states = {
    aired:[tr("Nouvel épisode diffusé"),"info"],
    restored:[tr("De nouveau disponible"),"success"], pending:[tr("Demande envoyée"),"wait"], accepted:[tr("Demande acceptée"),"info"], added:[tr("Ajouté à ta bibliothèque"),"success"],
    refused:[tr("Demande refusée"),"danger"], not_found:[tr("Média introuvable"),"danger"], queued:[tr("En attente de téléchargement"),"wait"],
    running:[tr("Téléchargement en cours"),"info"], done:[tr("Téléchargement terminé"),"success"], error:[tr("Téléchargement échoué"),"danger"],
    cancelled:[tr("Téléchargement annulé"),"wait"], interrupted:[tr("Téléchargement interrompu"),"wait"], auth_required:[tr("Connexion YouTube requise"),"wait"]
  };
  const kinds = {movie:tr("Film"),tv:tr("Série"),clip:tr("Clip"),track:tr("Musique"),youtube:"YouTube",storage:tr("Stockage")};
  const uid = () => typeof Auth !== "undefined" ? Auth.user?.id || null : null;
  const reduced = () => matchMedia("(prefers-reduced-motion: reduce)").matches || document.documentElement.matches(".perf,.cv-reduce-motion") || document.body.classList.contains("no-animations");
  const updatePhases = {
    available:[tr("Mise à jour disponible"),"info"],
    "waiting-playback":[tr("En attente de la fin de la lecture"),"wait"],
    downloading:[tr("Téléchargement en cours"),"info"],
    ready:[tr("Vérifiée et prête à installer"),"success"],
    "waiting-idle":[tr("Prête · en attente d’inactivité"),"wait"],
    installing:[tr("Installation en cours"),"info"],
    installed:[tr("Mise à jour installée"),"success"],
  };
  let bell, panel, list, message, detail, badge, timer, toastTimer, toastEl;
  let desktopUpdates, updateSlot, updateFilter, playerBell, panelAnchor, updateNotice;
  let updateRevision = 0, markingVersion = null;
  let account = null, generation = 0, revision = null, items = [], unread = 0, total = 0, next = null, active = false;
  let opened = false, initialized = false, highest = 0, busy = false, filter = "all", category = "all", loadingMore = false, deferred = false;
  let clearing = false, mutation = 0, cleared = false;
  const controllers = new Set(), removing = new Set(), toastQueue = [];
  function normalizeItem(item) {
    const info=window.CvYoutubeSession?.explain(item.body);
    return {...item,body:info?.message ?? String(item.body||"").replace(/\x1b\[[0-?]*[ -/]*[@-~]/g,""),
      state:info?.auth && item.state==="error"?"auth_required":item.state};
  }

  async function request(path = "", method = "GET", data) {
    const epoch = generation, controller = new AbortController();
    controllers.add(controller);
    const timeout = setTimeout(() => controller.abort(), 12000);
    try {
      const r = await fetch((API.BASE || "") + "/api/notifications" + path, {
        method, headers:API._headers(), credentials:"same-origin", cache:"no-store", signal:controller.signal,
        ...(data === undefined ? {} : {body:JSON.stringify(data)})
      });
      if (epoch !== generation) throw new DOMException("Compte modifié", "AbortError");
      const body = await r.json().catch(() => ({}));
      if (!r.ok) {
        const error = new Error(r.status === 404 && !path.startsWith("/" ) ? tr("Redémarre le serveur pour activer les notifications personnelles.") : body.error || tr("Les notifications sont momentanément indisponibles."));
        error.status = r.status; throw error;
      }
      return body;
    } finally { clearTimeout(timeout); controllers.delete(controller); }
  }

  function cover(t) {
    if (t.poster_path) return API.imageUrl(t.poster_path, "w185");
    if (t.kind === "track" && (t.track?.id || t.result)) return API.musicCoverUrl(t.track?.id || t.result);
    if (t.clip_id) return API.mvThumbUrl(t.clip_id);
    if (t.kind === "youtube" && (t.file_path || t.result)) return API.youtubeThumbUrl(t.file_path || t.result);
    if (/^[A-Za-z0-9_-]{11}$/.test(t.yt_id || "")) return API.imageUrl(`https://i.ytimg.com/vi/${t.yt_id}/hqdefault.jpg`, "w300");
    return "";
  }
  function art(t, cls = "") {
    const src = cover(t);
    return `<span class="cv-notice-art ${cls}${["movie","tv"].includes(t.kind) ? " is-poster" : ""}">${icon(t.kind === "track" ? "music" : "play")}${src ? `<img src="${E(src)}" alt="" loading="lazy" decoding="async">` : ""}</span>`;
  }
  function label(t) {
    if (t.kind !== "tv") return kinds[t.kind] || tr("Média");
    return t.episode ? tr("Série · S{s} E{e}", {s:String(t.season || 0).padStart(2,"0"), e:String(t.episode).padStart(2,"0")}) : t.season ? tr("Série · Saison {n}", {n:t.season}) : tr("Série");
  }
  function ago(ts) {
    const seconds = Math.max(0, Date.now()/1000 - ts);
    if (seconds < 60) return tr("À l’instant");
    const f = new Intl.RelativeTimeFormat(cvI18n.loc("fr"), {numeric:"auto"});
    return seconds < 3600 ? f.format(-Math.floor(seconds/60),"minute") : seconds < 86400 ? f.format(-Math.floor(seconds/3600),"hour") : f.format(-Math.floor(seconds/86400),"day");
  }
  function updateBadge() {
    const updateUnread = updateNotice && !updateNotice.read ? 1 : 0;
    const combined = unread + updateUnread;
    badge.textContent = combined > 99 ? "99+" : String(combined); badge.hidden = combined < 1;
    bell.setAttribute("aria-label", combined ? tr("Mes notifications, {n} non lues", {n:combined}) : tr("Mes notifications"));
    if (playerBell) {
      playerBell.hidden = !updateNotice;
      playerBell.querySelector(".cv-notice-badge").hidden = !updateUnread;
    }
    panel.querySelector("[data-count]").textContent = combined ? trn(combined, "{n} non lue", "{n} non lues") : tr("Tout est à jour");
    const clear=panel.querySelector("[data-clear]");clear.disabled = !total || clearing;
    const clearLabel = updateNotice ? tr("Supprimer mes notifications") : tr("Tout supprimer");
    clear.querySelector("span").textContent=clearing?tr("Suppression…"):`${clearLabel}${total ? " · "+total : ""}`;
    clear.setAttribute("aria-label",`${tr("Supprimer toutes mes notifications")}${total?" ("+total+")":""}`);
    panel.querySelector("[data-read]").disabled = !combined || clearing;
  }
  function setFilter(value, type) {
    if (type === "filter") filter = value; else category = value;
    panel.querySelectorAll(`[data-${type}]`).forEach(button =>
      button.setAttribute("aria-pressed", String(button.dataset[type] === value)));
  }
  function renderUpdate() {
    if (!updateSlot) return false;
    updateFilter.hidden = !updateNotice;
    if (!updateNotice && category === "windows-update") setFilter("all", "category");
    const visible = !!updateNotice && (category === "all" || category === "windows-update") &&
      (filter === "all" || !updateNotice.read);
    updateSlot.hidden = !visible;
    if (!visible) {
      if (opened && updateSlot.contains(document.activeElement)) panel.querySelector("[data-close]").focus({preventScroll:true});
      return false;
    }
    const notice = updateNotice;
    const signature = JSON.stringify([notice, markingVersion]);
    if (updateSlot.dataset.signature === signature) return true;
    const focused = updateSlot.contains(document.activeElement);
    const [phase, tone] = updatePhases[notice.phase];
    const date = new Date(notice.createdAt);
    updateSlot.dataset.signature = signature;
    updateSlot.innerHTML = `<div class="cv-notice-card${notice.read ? "" : " is-unread"}" data-tone="${tone}">
      <div class="cv-notice-open cv-update-notice-copy"><span class="cv-notice-art" aria-hidden="true">${icon("update")}</span>
      <span class="cv-notice-copy"><span class="cv-notice-meta">${tr("CinéVault pour Windows")}<time datetime="${date.toISOString()}">${E(ago(notice.createdAt/1000))}</time></span>
      <strong>Version ${E(notice.version)}</strong><span class="cv-notice-status" role="status"><i></i>${E(phase)}</span></span></div>
      ${notice.read ? "" : `<div class="cv-notice-actions"><button type="button" data-update-read ${markingVersion === notice.version ? "disabled" : ""}>${icon("check")}${tr("Marquer comme lue")}</button></div>`}</div>`;
    updateSlot.querySelector("[data-update-read]")?.addEventListener("click", markUpdateRead);
    if (focused && opened) (updateSlot.querySelector("[data-update-read]:not(:disabled)") || panel.querySelector("[data-close]")).focus({preventScroll:true});
    return true;
  }
  function applyUpdate(value) {
    const valid = value && typeof value.version === "string" && /^\d{1,9}\.\d{1,9}\.\d{1,9}$/.test(value.version) &&
      Object.hasOwn(updatePhases, value.phase) && Number.isSafeInteger(value.createdAt) &&
      value.createdAt >= 0 && value.createdAt <= 8.64e15 && typeof value.read === "boolean";
    if (value != null && !valid) return;
    updateRevision++;
    updateNotice = valid ? { version:value.version, phase:value.phase, createdAt:value.createdAt, read:value.read } : null;
    render();
    if (opened && panelAnchor === playerBell && playerBell.hidden) position();
  }
  async function refreshUpdate() {
    if (!desktopUpdates) return;
    const serial = updateRevision;
    try {
      const notice = await desktopUpdates.state();
      if (serial === updateRevision) applyUpdate(notice);
    } catch (_) {}
  }
  async function markUpdateRead() {
    if (!updateNotice || updateNotice.read || markingVersion) return;
    const version = markingVersion = updateNotice.version;
    const serial = updateRevision;
    render();
    try {
      const result = await desktopUpdates.markRead(version);
      if (serial === updateRevision) applyUpdate(result);
      else if (result?.read && result.version === updateNotice?.version)
        applyUpdate({...updateNotice, read:true});
    } catch (_) {
      status(tr("Impossible de marquer cette mise à jour comme lue."));
    } finally {
      markingVersion = null;
      render();
    }
  }
  function card(item) {
    const t = item.target, [status,tone] = states[item.state] || [item.state,"wait"];
    const available = ["done","added"].includes(item.state), downloading = ["queued","running"].includes(item.state);
    const pct = Math.max(0,Math.min(100,Number(item.progress?.pct)||0));
    const row = document.createElement("article"); row.className = "cv-notice"; row.dataset.id = item.id;
    row.innerHTML = `<div class="cv-notice-trash" aria-hidden="true"><span>${icon("trash")}${tr("Supprimer")}</span><span>${tr("Supprimer")}${icon("trash")}</span></div>
      <div class="cv-notice-card${item.read_at ? "" : " is-unread"}" data-tone="${tone}">
        <button class="cv-notice-open" type="button" data-action="details" aria-label="${tr("Détails : {title}", {title:E(item.title)})}">
          ${art(t)}<span class="cv-notice-copy"><span class="cv-notice-meta">${E(label(t))}<time datetime="${new Date(item.created_at*1000).toISOString()}">${E(ago(item.created_at))}</time></span>
          <strong>${E(item.title)}</strong><span class="cv-notice-status"><i></i>${E(status)}</span>${item.body ? `<span class="cv-notice-body">${E(item.body)}</span>` : ""}</span></button>
        <button type="button" class="cv-notice-delete" data-action="delete" aria-label="${tr("Supprimer : {title}", {title:E(item.title)})}" title="${tr("Supprimer")}">${icon("trash")}</button>
        ${downloading ? `<div class="cv-notice-progress"><span>${E(item.progress?.phase || item.body || status)}</span><b>${tr("{n} %", {n:pct})}</b><progress max="100" value="${pct}" aria-label="${tr("Progression du téléchargement")}"></progress></div>` : ""}
        <div class="cv-notice-actions"><button type="button" data-action="details">${icon("info")}${t.kind==="storage"?tr("Voir les films"):tr("Détails")}</button>${available ? `<button type="button" class="cv-notice-play" data-action="play">${icon("play")}${tr("Lire")}</button>` : ""}${!item.read_at ? `<button type="button" class="cv-notice-read" data-action="read" aria-label="${tr("Marquer comme lue")}" title="${tr("Marquer comme lue")}">${icon("check")}</button>` : ""}</div>
      </div>`;
    row.dataset.signature = JSON.stringify(item);
    wireSwipe(row); return row;
  }
  function render(fresh = []) {
    if(clearing){updateBadge();return;}
    const visibleUpdate = renderUpdate();
    const focus = document.activeElement, focusedId = focus?.closest(".cv-notice")?.dataset.id, focusedAction = focus?.dataset.action;
    const visible = items.filter(i => !removing.has(i.id) && (filter === "all" || !i.read_at) && (category === "all" || i.target.kind === category));
    const wanted = new Set(visible.map(i=>String(i.id)));
    for (const el of [...list.children]) if (!wanted.has(el.dataset.id) && !removing.has(+el.dataset.id)) el.remove();
    visible.forEach((item,index) => {
      let row = list.querySelector(`[data-id="${item.id}"]`);
      if (row?.classList.contains("is-dragging")) { deferred = true; return; }
      if (!row || row.dataset.signature !== JSON.stringify(item)) {
        const replacement = card(item);
        if (row) row.replaceWith(replacement);
        row = replacement;
      }
      if (list.children[index] !== row) list.insertBefore(row,list.children[index] || null);
      if (fresh.includes(item.id) && opened && !reduced()) row.animate([{opacity:0,transform:"translateY(-12px)"},{opacity:1,transform:"translateY(0)"}],{duration:330,easing:"cubic-bezier(.2,.7,.2,1)"});
    });
    if (focusedId && focusedAction && !document.contains(focus)) list.querySelector(`[data-id="${focusedId}"] [data-action="${focusedAction}"]`)?.focus({preventScroll:true});
    panel.querySelector(".cv-notice-empty").hidden = visibleUpdate || !!visible.length;
    const empty=panel.querySelector(".cv-notice-empty");empty.classList.toggle("is-cleared",cleared&&!items.length);
    empty.querySelector("strong").textContent=cleared&&!items.length?tr("Tout est rangé"):tr("Une place pour tes nouveautés");
    empty.querySelector("p").textContent=cleared&&!items.length?tr("Tes notifications ont été supprimées. Les prochaines arriveront ici."):tr("Tes demandes et téléchargements apparaîtront ici. Ces notifications sont visibles uniquement par toi.");
    panel.querySelector("[data-more]").hidden = !next || category === "windows-update";
    panel.querySelector("[data-more]").disabled = loadingMore;
    updateBadge();
  }
  function status(text = "", origin = "action") { message.textContent = text; message.hidden = !text; message.dataset.origin=origin; }
  function schedule(ms) { clearTimeout(timer); if (account && !document.hidden) timer = setTimeout(poll,ms ?? (active || opened ? 3000 : 8000)); }
  async function poll(force = false) {
    if (!account || document.hidden) return;
    if(clearing){schedule(1000);return;}
    if (busy) return;
    busy = true; const epoch = generation, serial=mutation;
    try {
      const d = await request(!force && revision !== null ? `?revision=${revision}` : "");
      if (epoch !== generation || serial!==mutation) return;
      unread=d.unread; total=d.total; active=d.active;
      if (!d.unchanged) {
        const fresh = initialized ? d.items.filter(i=>i.id>highest).map(i=>i.id) : [];
        const tail = items.filter(i=>d.next_before && i.id<d.next_before);
        items = [...d.items.map(normalizeItem),...tail]; next = tail.length ? next : d.next_before;
        highest = Math.max(highest,...d.items.map(i=>i.id),0); revision=d.revision;
        render(fresh);
        if (!opened) d.items.filter(i=>fresh.includes(i.id) && !i.read_at && !["queued","running","pending"].includes(i.state)).map(normalizeItem).reverse().forEach(i=>toastQueue.push(i));
        showArrival();
      } else updateBadge();
      initialized = true; if(message.dataset.origin==="poll")status();
    } catch(e) { if(epoch===generation && e.name!=="AbortError") status(e.message,"poll"); }
    finally { if(epoch===generation) { busy=false; schedule(); } }
  }
  async function more() {
    if(!next || loadingMore || clearing) return;
    loadingMore=true; const epoch=generation, serial=mutation; render();
    try { const d=await request(`?before=${next}`); if(epoch!==generation)return;
      if(serial!==mutation)return;
      const seen=new Set(items.map(i=>i.id)); items.push(...d.items.filter(i=>!seen.has(i.id)).map(normalizeItem)); next=d.next_before; render();
    } catch(e) { if(epoch===generation && e.name!=="AbortError")status(e.message); }
    finally { if(epoch===generation){loadingMore=false;render();} }
  }
  function position() {
    if(!bell)return;
    const current=panelAnchor?.getClientRects().length ? panelAnchor : bell;
    const b=current.getBoundingClientRect(), vp=window.visualViewport;
    const viewportWidth=Math.min(innerWidth,vp?.width || innerWidth),viewportHeight=Math.min(innerHeight,vp?.height || innerHeight);
    const width=Math.min(490,viewportWidth-24), left=Math.max(12,Math.min(b.right-width,viewportWidth-width-12));
    const top=Math.max(12,b.bottom+12), height=Math.max(150,viewportHeight-top-16);
    panel.style.width=width+"px"; panel.style.left=left+"px"; panel.style.top=top+"px"; panel.style.maxHeight=height+"px";
    if(toastEl){toastEl.style.width=width+"px";toastEl.style.left=left+"px";toastEl.style.top=top+"px";}
  }
  function open(anchor = bell) {
    panelAnchor=anchor;
    if(opened){position();return;}
    opened=true; panel.hidden=false; position(); bell.setAttribute("aria-expanded","true");
    clearArrival(); toastQueue.length=0;
    if(!reduced())panel.animate([{opacity:0,transform:"translateY(-10px) scale(.97)"},{opacity:1,transform:"translateY(0) scale(1)"}],{duration:260,easing:"cubic-bezier(.2,.8,.2,1)"});
    panel.querySelector("[data-close]").focus({preventScroll:true});
    if(!account && !updateNotice)status(tr("Connecte-toi pour retrouver tes notifications."));
    else if(account)poll(true);
  }
  function close(restore = true) {
    opened=false; panel.hidden=true; bell.setAttribute("aria-expanded","false");
    panel.classList.remove("is-over-player");
    playerBell?.setAttribute("aria-expanded","false");
    if(restore)(panelAnchor?.getClientRects().length ? panelAnchor : bell).focus({preventScroll:true});
    panelAnchor=null; schedule();
  }
  async function read(ids, through) {
    const epoch=generation;
    try { await request("/read","POST",through===undefined?{ids}:{through_id:through}); if(epoch!==generation)return;
      let count=0; for(const i of items)if(!i.read_at && (through===undefined?ids.includes(i.id):i.id<=through)){i.read_at=Date.now()/1000;count++;}
      unread=through===undefined?Math.max(0,unread-count):items.filter(i=>!i.read_at).length; render(); poll(true);
    } catch(e) {if(epoch===generation && e.name!=="AbortError")status(e.message);}
  }
  async function animateOut(row, direction = 1, delay = 0) {
    if(!row || reduced())return;
    const h=row.getBoundingClientRect().height;
    const animation=row.animate([{opacity:1,transform:getComputedStyle(row).transform,height:h+"px",marginBottom:"8px"},
      {opacity:0,transform:`translateX(${direction*120}%)`,height:h+"px",marginBottom:"8px",offset:.65},
      {opacity:0,transform:`translateX(${direction*120}%)`,height:"0px",marginBottom:"0px"}],{duration:380,delay,easing:"cubic-bezier(.3,.65,.3,1)",fill:"forwards"});
    await animation.finished.catch(()=>{});
  }
  async function remove(id, direction = 1) {
    if(removing.has(id))return;
    const row=list.querySelector(`[data-id="${id}"]`), epoch=generation;
    const restoreFocus=row?.contains(document.activeElement),neighbor=row?.nextElementSibling || row?.previousElementSibling;
    removing.add(id);row?.classList.add("is-removing");
    try { await request("/"+id,"DELETE"); if(epoch!==generation)return;
      await animateOut(row,direction); if(epoch!==generation)return;
      const item=items.find(i=>i.id===id); if(item&&!item.read_at)unread=Math.max(0,unread-1);
      items=items.filter(i=>i.id!==id);total=Math.max(0,total-1);row?.remove();render();
      if(restoreFocus&&opened)(neighbor?.querySelector(".cv-notice-open") || panel.querySelector("[data-close]")).focus({preventScroll:true});
    } catch(e) {if(epoch===generation && e.name!=="AbortError"){row?.querySelector(".cv-notice-card")?.style.removeProperty("transform");status(e.message);}}
    finally {if(epoch===generation){removing.delete(id);row?.classList.remove("is-removing");render();poll(true);}}
  }
  async function clearAll() {
    if(!total || clearing || removing.size)return;
    const through=Math.max(highest,...items.map(i=>i.id)), epoch=generation, ids=items.filter(i=>i.id<=through).map(i=>i.id);
    clearing=true;mutation++;status();updateBadge();panel.setAttribute("aria-busy","true");
    ids.forEach(i=>removing.add(i));
    try {await request("","DELETE",{through_id:through});if(epoch!==generation)return;
      const rows=[...list.children].filter(r=>+r.dataset.id<=through),viewport=panel.querySelector(".cv-notice-scroll").getBoundingClientRect();
      panel.classList.add("is-clearing");
      if(!reduced()){
        const animations=rows.filter(r=>{const b=r.getBoundingClientRect();return b.bottom>=viewport.top&&b.top<=viewport.bottom;}).map((r,i)=>{
          r.classList.add("is-removing");r.classList.toggle("is-swiping-right",i%2===0);
          return r.querySelector(".cv-notice-card").animate([{opacity:1,transform:"translateX(0) scale(1)"},{opacity:.8,transform:`translateX(${i%2?-20:20}%) scale(.97)`,offset:.4},{opacity:0,transform:`translateX(${i%2?-115:115}%) scale(.9)`}],{duration:420,delay:Math.min(i,6)*45,easing:"cubic-bezier(.4,0,.2,1)",fill:"forwards"}).finished.catch(()=>{});
        });
        panel.querySelector("[data-clear] svg").animate([{transform:"rotate(0) scale(1)"},{transform:"rotate(-12deg) scale(1.2)"},{transform:"rotate(10deg) scale(1.1)"},{transform:"rotate(0) scale(1)"}],{duration:600});
        await Promise.all(animations);
      }
      if(epoch!==generation)return;items=items.filter(i=>i.id>through);unread=items.filter(i=>!i.read_at).length;total=items.length;next=null;
      for(const r of [...list.children])if(+r.dataset.id<=through)r.remove();
      for(let i=toastQueue.length-1;i>=0;i--)if(toastQueue[i].id<=through)toastQueue.splice(i,1);
      clearArrival();cleared=true;revision=null;mutation++;
    } catch(e){if(epoch===generation&&e.name!=="AbortError")status(e.message);}
    finally {if(epoch===generation){clearing=false;panel.classList.remove("is-clearing");panel.removeAttribute("aria-busy");ids.forEach(i=>removing.delete(i));render();
      const empty=panel.querySelector(".cv-notice-empty");if(cleared&&!items.length&&!reduced())empty.animate([{opacity:0,transform:"translateY(15px) scale(.96)"},{opacity:1,transform:"none"}],{duration:350,easing:"cubic-bezier(.2,.8,.2,1)"});
      if(opened)panel.querySelector("[data-close]").focus({preventScroll:true});poll(true);}}
  }
  function wireSwipe(row) {
    let gesture=null, suppress=false;
    row.addEventListener("pointerdown",e=>{
      if(clearing || e.button!==0 || e.target.closest(".cv-notice-actions,.cv-notice-delete") || removing.has(+row.dataset.id))return;
      gesture={id:e.pointerId,x:e.clientX,y:e.clientY,time:performance.now(),dx:0,locked:false};
    });
    row.addEventListener("pointermove",e=>{
      if(!gesture || gesture.id!==e.pointerId)return;
      const dx=e.clientX-gesture.x,dy=e.clientY-gesture.y;
      if(!gesture.locked){if(Math.abs(dy)>12&&Math.abs(dy)>Math.abs(dx)){gesture=null;return;}
        if(Math.abs(dx)<10||Math.abs(dx)<Math.abs(dy)*1.15)return;
        gesture.locked=true;row.classList.add("is-dragging");row.setPointerCapture(e.pointerId);}
      gesture.dx=dx;row.querySelector(".cv-notice-card").style.transform=`translateX(${dx}px)`;
      row.classList.toggle("is-swiping-right",dx>0);e.preventDefault();
    });
    const finish=(e,cancelled=false)=>{
      if(!gesture||gesture.id!==e.pointerId)return;
      const g=gesture;gesture=null;row.classList.remove("is-dragging");
      if(!g.locked)return;
      suppress=true;setTimeout(()=>{suppress=false;},250);
      if(row.hasPointerCapture(e.pointerId))row.releasePointerCapture(e.pointerId);
      const speed=Math.abs(g.dx)/Math.max(1,performance.now()-g.time);
      if(!cancelled && (Math.abs(g.dx)>Math.min(110,row.clientWidth*.27)||(Math.abs(g.dx)>45&&speed>.65)))remove(+row.dataset.id,Math.sign(g.dx));
      else row.querySelector(".cv-notice-card").style.removeProperty("transform");
      if(deferred){deferred=false;render();}
    };
    row.addEventListener("pointerup",e=>finish(e));row.addEventListener("pointercancel",e=>finish(e,true));
    row.addEventListener("click",e=>{if(suppress){e.preventDefault();e.stopImmediatePropagation();}},true);
  }
  async function act(item, play = false) {
    const epoch=generation;status();
    try {
      const d=await request(`/${item.id}/target`);if(epoch!==generation)return;
      const t=d.target;read([item.id]);
      if(play&&!t.available)throw new Error(tr("Ce média n’est pas encore disponible dans ta bibliothèque."));
      close(false);
      if(t.kind==="storage"){setView("movies");return;}
      if(t.kind==="movie"){
        if(t.file_path){await openMovieDetail(t.file_path);if(play&&epoch===generation)document.getElementById("detail-play-btn")?.click();}
        else if(t.tmdb_id)await openRqDetail(t.tmdb_id,"movie");
      } else if(t.kind==="tv"){
        if(t.show_key){
          await openSeriesDetail(t.show_key);if(epoch!==generation)return;
          const series=typeof _currentSeries!=="undefined"?_currentSeries:null;
          const ep=series?.episodes?.find(e=>+e.season_number===+t.season&&+e.episode_number===+t.episode);
          if(t.season||t.episode)showSeason(+t.season||0,ep?{focusFp:ep.file_path}:{});
          if(play){if(ep?.file_path)_cvPlayEpisode(series,ep);else if(t.episode)throw new Error(tr("Cet épisode n’est pas disponible."));else if(t.season){const first=series?.episodes?.filter(e=>+e.season_number===+t.season&&e.file_path).sort((a,b)=>a.episode_number-b.episode_number)[0];if(first)_cvPlayEpisode(series,first);}else document.getElementById("series-play-btn")?.click();}
          else if(t.season&&!ep)document.getElementById("episodes-list")?.scrollIntoView({block:"center",behavior:reduced()?"instant":"smooth"});
        }else if(t.tmdb_id)await openRqDetail(t.tmdb_id,"tv");
      } else if(play) await playMedia(t,epoch); else quickDetail(item,t);
    }catch(e){if(epoch===generation&&e.name!=="AbortError"){if(!opened)open();status(e.message);}}
  }
  async function playMedia(t,epoch=generation) {
    if(epoch!==generation)return;
    if(t.kind==="youtube"&&t.file_path)Player.open(t.file_path,t.title,typeof _getProgress==="function"&&typeof _resumeStart==="function"?_resumeStart(_getProgress(t.file_path)):0);
    else if(t.kind==="track"&&t.track){setView("music");Music.play([t.track],0);}
    else if(t.kind==="clip"&&t.clip_id){setView("musicvideo");Clips.init();await Clips.reload();if(epoch===generation)Clips.play(t.clip_id);}
  }
  function quickDetail(item,t) {
    if(detail.open)detail.close();
    const [s,tone]=states[item.state]||[item.state,"wait"];
    const retry=t.kind==="youtube"&&/^[A-Za-z0-9_-]{11}$/.test(t.yt_id||"")&&!t.available&&["error","auth_required","interrupted","cancelled"].includes(item.state);
    detail.innerHTML=`<button type="button" class="cv-notice-detail-close" aria-label="${tr("Fermer")}">${icon("close")}</button><div class="cv-notice-detail-art">${art(t)}</div><div class="cv-notice-detail-copy"><span class="cv-notice-kicker">${E(label(t))}</span><h2>${E(t.title||item.title)}</h2><p>${E(t.artist||t.channel||t.track?.album||"")}</p><span class="cv-notice-status" data-tone="${tone}">${icon(t.available?"check":"info")}${E(s)}</span><p>${E(item.body)}</p>${t.quality?`<p>${tr("Qualité · {q}", {q:E(t.quality)})}</p>`:""}<div class="cv-notice-detail-actions">${t.available?`<button type="button" data-detail-play>${icon("play")}${tr("Lire")}</button>`:""}${retry?`<button type="button" data-retry>${tr("Réessayer le téléchargement")}</button>`:""}${item.state==="auth_required"&&typeof Auth!=="undefined"&&Auth.isAdmin?`<button type="button" data-session>${tr("Configurer la session YouTube")}</button>`:""}${t.track?.album_key?`<button type="button" data-album>${tr("Voir l’album")}</button>`:""}${t.clip_id&&t.artist?`<button type="button" data-artist>${tr("Voir l’artiste")}</button>`:""}</div>${!t.available&&["queued","running","pending","accepted"].includes(item.state)?`<p class="cv-notice-body">${tr("La lecture sera disponible lorsque le fichier sera ajouté à la bibliothèque.")}</p>`:""}<p data-retry-message role="status" hidden></p></div>`;
    detail.querySelector(".cv-notice-detail-close").onclick=()=>detail.close();
    detail.querySelector("[data-session]")?.addEventListener("click",()=>{detail.close();window.CvYoutubeSession?.open();});
    detail.querySelector("[data-retry]")?.addEventListener("click",async e=>{
      const epoch=generation,button=e.currentTarget,msg=detail.querySelector("[data-retry-message]");button.disabled=true;
      try{const result=await API.ytDownload({url:"https://www.youtube.com/watch?v="+t.yt_id,title:t.title||item.title,channel:t.channel||""});if(epoch!==generation)return;if(result.ok===false)throw new Error(result.error||tr("Le téléchargement n’a pas pu être relancé."));msg.textContent=tr("Téléchargement remis en file, en qualité maximale disponible.");msg.hidden=false;revision=null;poll(true);}
      catch(err){if(epoch===generation){msg.textContent=err.message;msg.hidden=false;button.disabled=false;}}
    });
    detail.querySelector("[data-detail-play]")?.addEventListener("click",()=>{detail.close();act(item,true);});
    detail.querySelector("[data-album]")?.addEventListener("click",()=>{detail.close();setView("music");Music._openAlbum(t.track.album_key,t.track,false);});
    detail.querySelector("[data-artist]")?.addEventListener("click",async()=>{const epoch=generation;detail.close();try{setView("musicvideo");Clips.init();await Clips.reload();if(epoch===generation)Clips.openArtist(t.artist);}catch(e){if(epoch===generation){open();status(e.message);}}});
    detail.showModal();
  }
  function clearArrival(){clearTimeout(toastTimer);toastEl?.remove();toastEl=null;}
  function showArrival() {
    if(toastEl||opened||document.hidden||!toastQueue.length)return;
    const item=toastQueue.shift();if(!items.some(i=>i.id===item.id)||removing.has(item.id))return showArrival();
    toastEl=document.createElement("aside");toastEl.className="cv-notice-arrival";toastEl.setAttribute("role","status");
    toastEl.innerHTML=`${art(item.target)}<button type="button" class="cv-notice-arrival-open"><small>${E(states[item.state]?.[0]||tr("Nouvelle notification"))}</small><strong>${E(item.title)}</strong><span>${tr("Afficher les détails")}</span></button><button type="button" class="cv-notice-arrival-close" aria-label="${tr("Ranger dans les notifications")}">${icon("close")}</button>`;
    document.body.append(toastEl);position();
    const epoch=generation;
    const fold=async()=>{
      const el=toastEl;if(!el)return;clearTimeout(toastTimer);
      if(!reduced()){const a=el.getBoundingClientRect(),b=bell.getBoundingClientRect();await el.animate([{opacity:1,transform:"translate(0,0) scale(1)"},{opacity:0,transform:`translate(${b.left+b.width/2-a.left-a.width/2}px,${b.top-a.top}px) scale(.08)`}],{duration:430,easing:"cubic-bezier(.4,0,.2,1)"}).finished.catch(()=>{});}
      if(epoch!==generation)return;if(toastEl===el){clearArrival();showArrival();}
      if(!reduced())bell.animate([{transform:"rotate(0deg)"},{transform:"rotate(-12deg)"},{transform:"rotate(10deg)"},{transform:"rotate(0deg)"}],{duration:360});
    };
    toastEl.querySelector(".cv-notice-arrival-open").onclick=()=>{clearArrival();act(item);};
    toastEl.querySelector(".cv-notice-arrival-close").onclick=fold;
    if(!reduced())toastEl.animate([{opacity:0,transform:"translateY(-14px) scale(.96)"},{opacity:1,transform:"translateY(0) scale(1)"}],{duration:350,easing:"cubic-bezier(.2,.8,.2,1)"});
    toastTimer=setTimeout(fold,5500);
    toastEl.addEventListener("pointerenter",()=>clearTimeout(toastTimer));toastEl.addEventListener("pointerleave",()=>{toastTimer=setTimeout(fold,3000);});
    toastEl.addEventListener("focusin",()=>clearTimeout(toastTimer));
  }
  function accountChanged() {
    const nextAccount=uid();if(account===nextAccount)return;
    generation++;account=nextAccount;clearTimeout(timer);controllers.forEach(c=>c.abort());controllers.clear();
    busy=false;loadingMore=false;clearing=false;cleared=false;mutation++;initialized=false;revision=null;highest=0;items=[];unread=total=0;next=null;active=false;
    panel?.classList.remove("is-clearing");panel?.removeAttribute("aria-busy");
    removing.clear();toastQueue.length=0;clearArrival();detail?.close();detail?.replaceChildren();
    if(panel){list.replaceChildren();render();status();close(false);}
    schedule(0);
  }
  function init() {
    bell=document.getElementById("cv-activity-btn");if(!bell)return;
    badge=document.createElement("span");badge.className="cv-notice-badge";badge.hidden=true;bell.append(badge);
    panel=document.createElement("section");panel.id="cv-notifications";panel.className="cv-notifications";panel.hidden=true;panel.setAttribute("role","dialog");panel.setAttribute("aria-label",tr("Mes notifications"));
    panel.innerHTML=`<header class="cv-notice-header"><span class="cv-notice-emblem">${icon("bell")}</span><div><span class="cv-notice-kicker">${tr("TON ESPACE PERSONNEL")}</span><h2>Notifications <span data-count></span></h2></div><button type="button" data-close aria-label="${tr("Fermer les notifications")}">${icon("close")}</button></header>
      <div class="cv-notice-toolbar"><div role="group" aria-label="${tr("Notifications à afficher")}"><button type="button" data-filter="all" aria-pressed="true">${tr("Toutes")}</button><button type="button" data-filter="unread" aria-pressed="false">${tr("Non lues")}</button></div><button type="button" data-read title="${tr("Tout marquer comme lu")}">${icon("check")}${tr("Tout lire")}</button></div>
      <nav class="cv-notice-categories" aria-label="${tr("Type de notification")}">${[["all",tr("Tout")],...Object.entries(kinds)].map(([k,v])=>`<button type="button" data-category="${k}" aria-pressed="${k==="all"}">${v}</button>`).join("")}<button type="button" data-category="windows-update" aria-pressed="false" hidden>${tr("Mises à jour")}</button></nav>
      <p class="cv-notice-message" role="status" hidden></p><div class="cv-notice-scroll"><article class="cv-notice cv-update-notice" hidden></article><div class="cv-notice-list"></div><div class="cv-notice-empty">${icon("bell")}<strong>${tr("Une place pour tes nouveautés")}</strong><p>${tr("Tes demandes et téléchargements apparaîtront ici.")}<br>${tr("Ces notifications sont visibles uniquement par toi.")}</p></div><button type="button" data-more hidden>${tr("Afficher les précédentes")}</button></div>
      <footer class="cv-notice-footer"><span>${tr("Glisse une notification")}<br>${tr("à gauche ou à droite")}</span><button type="button" data-clear>${icon("trash")}<span>${tr("Tout supprimer")}</span></button></footer>`;
    detail=document.createElement("dialog");detail.className="cv-notice-detail";detail.setAttribute("aria-label",tr("Détails du média"));
    document.body.append(panel,detail);list=panel.querySelector(".cv-notice-list");message=panel.querySelector(".cv-notice-message");
    updateSlot=panel.querySelector(".cv-update-notice");updateFilter=panel.querySelector("[data-category=windows-update]");
    initDesktopUpdates();
    bell.onclick=()=>opened?close():open();panel.querySelector("[data-close]").onclick=()=>close();
    panel.querySelector("[data-clear]").onclick=clearAll;
    panel.querySelector("[data-read]").onclick=()=>{if(unread)read([],highest);if(updateNotice&&!updateNotice.read)markUpdateRead();};
    panel.querySelector("[data-more]").onclick=more;
    panel.querySelectorAll("[data-filter]").forEach(b=>b.onclick=()=>{setFilter(b.dataset.filter,"filter");render();});
    panel.querySelectorAll("[data-category]").forEach(b=>b.onclick=()=>{setFilter(b.dataset.category,"category");render();});
    list.addEventListener("click",async e=>{const b=e.target.closest("[data-action]"),row=b?.closest(".cv-notice"),item=items.find(i=>i.id===+row?.dataset.id);if(!item||removing.has(item.id))return;
      const action=b.dataset.action;if(action==="delete")remove(item.id);else if(action==="read")read([item.id]);else {b.disabled=true;await act(item,action==="play");if(b.isConnected)b.disabled=false;}});
    document.addEventListener("keydown",e=>{if(opened&&e.key==="Escape"&&!detail.open){e.preventDefault();e.stopImmediatePropagation();close();}},true);
    document.addEventListener("pointerdown",e=>{if(opened&&!panel.contains(e.target)&&!bell.contains(e.target)&&!playerBell?.contains(e.target)&&!detail.open)close(false);});
    document.addEventListener("error",e=>{if(e.target instanceof HTMLImageElement&&e.target.closest(".cv-notice-art"))e.target.remove();},true);
    window.addEventListener("resize",position,{passive:true});window.visualViewport?.addEventListener("resize",position,{passive:true});
    document.addEventListener("visibilitychange",()=>{clearTimeout(timer);if(!document.hidden){poll(true);showArrival();}});
    document.addEventListener("cv:auth-changed",accountChanged);window.addEventListener("storage",e=>{if(e.key==="cv_token"){generation++;mutation++;controllers.forEach(c=>c.abort());account=null;busy=false;clearing=false;cleared=false;panel.classList.remove("is-clearing");panel.removeAttribute("aria-busy");initialized=false;removing.clear();clearArrival();toastQueue.length=0;items=[];unread=total=0;next=null;detail.close();detail.replaceChildren();list.replaceChildren();render();close(false);clearTimeout(timer);}});
    document.addEventListener("cv:library-change",()=>{revision=null;schedule(350);});
    render();accountChanged();
    window.CvNotifications={open,close,refresh:()=>poll(true),accountChanged};
  }
  function initDesktopUpdates() {
    const desktop = window.cinevaultDesktop;
    if (desktop?.theater?.isCompanion || !desktop?.updates) return;
    desktopUpdates = desktop.updates;
    const player = document.getElementById("player-overlay"), toolbar = player?.querySelector(".plx-top__end");
    if (toolbar) {
      playerBell = document.createElement("button");
      playerBell.type = "button"; playerBell.className = "plx-btn cv-playback-notice-btn"; playerBell.hidden = true;
      playerBell.title = tr("Notifications de mise à jour");
      playerBell.setAttribute("aria-label", playerBell.title);
      playerBell.setAttribute("aria-haspopup", "dialog");
      playerBell.setAttribute("aria-controls", panel.id);
      playerBell.setAttribute("aria-expanded", "false");
      playerBell.innerHTML = `${icon("bell")}<span class="cv-notice-badge" aria-hidden="true" hidden>1</span>`;
      toolbar.prepend(playerBell);
      playerBell.addEventListener("click", event => {
        event.stopPropagation();
        if (opened && panelAnchor === playerBell) close(); else openUpdate();
      });
      document.addEventListener("fullscreenchange", () => {
        const host = document.fullscreenElement === player ? player : document.body;
        if (panel.parentElement !== host) host.appendChild(panel);
        if (opened) position();
      });
    }
    desktopUpdates.onState(applyUpdate);
    desktopUpdates.onOpen(openUpdate);
    refreshUpdate();

    async function openUpdate() {
      await refreshUpdate();
      if (!updateNotice) return;
      const anchor = playerBell && player?.classList.contains("visible") &&
        !player.classList.contains("minimized") ? playerBell : bell;
      setFilter("all", "filter"); setFilter("windows-update", "category");
      render();
      status();
      panel.classList.add("is-over-player");
      open(anchor);
      playerBell?.setAttribute("aria-expanded", String(anchor === playerBell));
    }
  }
  if(document.readyState==="loading")document.addEventListener("DOMContentLoaded",init,{once:true});else init();
})();
