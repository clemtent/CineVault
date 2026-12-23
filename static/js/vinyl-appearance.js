/* Pressages sourcés : une seule file HTTP, aucun calcul de couleur depuis la pochette. */
(function (global) {
  'use strict';
  const SELECTOR = '.music-vinyl-record,.pip-vinyl-rotor,.mlc-vinyl-record,.mlc-sleeve,.malbum';
  const STYLE_ID = 'cv-vinyl-appearance-style';
  const CSS = "/* Couleurs documentées de pressages ; les pochettes locales restent au centre. */\n.music-vinyl-record .music-vinyl-rotor[data-cv-vinyl],.music-vinyl-record[data-cv-vinyl],.pip-root[data-theme=vinyl] .pip-vinyl-rotor[data-cv-vinyl] {\n  background-color: var(--cv-vinyl-base);\n  background-image: repeating-radial-gradient(circle at center,transparent 0 calc(2 * var(--cv-dp,1px)),color-mix(in srgb,var(--cv-vinyl-shadow) 28%,transparent) calc(2 * var(--cv-dp,1px)) calc(2.7 * var(--cv-dp,1px)),color-mix(in srgb,var(--cv-vinyl-light) 9%,transparent) calc(2.7 * var(--cv-dp,1px)) calc(3 * var(--cv-dp,1px)),transparent calc(3 * var(--cv-dp,1px)) calc(5 * var(--cv-dp,1px))),var(--cv-vinyl-pattern,linear-gradient(transparent,transparent));\n}\n[data-cv-vinyl][data-cv-vinyl-finish=transparent] {\n  --cv-vinyl-pattern: conic-gradient(from 25deg,transparent,color-mix(in srgb,var(--cv-vinyl-light) 25%,transparent),transparent 35%,color-mix(in srgb,var(--cv-vinyl-second) 40%,transparent),transparent 80%),radial-gradient(circle at 32% 28%,color-mix(in srgb,var(--cv-vinyl-light) 30%,transparent),transparent 66%);\n}\n[data-cv-vinyl][data-cv-vinyl-finish=marble] {\n  --cv-vinyl-pattern: repeating-conic-gradient(from 34deg,color-mix(in srgb,var(--cv-vinyl-second) 70%,transparent) 0 3deg,transparent 8deg 30deg,color-mix(in srgb,var(--cv-vinyl-third) 58%,transparent) 33deg 36deg,transparent 42deg 70deg),radial-gradient(ellipse at 22% 64%,var(--cv-vinyl-second),transparent 58%),radial-gradient(ellipse at 82% 25%,var(--cv-vinyl-third),transparent 62%);\n}\n[data-cv-vinyl][data-cv-vinyl-finish=splatter] {\n  --cv-vinyl-pattern: radial-gradient(ellipse at 26% 34%,var(--cv-vinyl-second) 0 2%,transparent 3%),radial-gradient(ellipse at 72% 65%,var(--cv-vinyl-third) 0 1.5%,transparent 2.6%),radial-gradient(ellipse at 62% 22%,var(--cv-vinyl-second) 0 1%,transparent 2%),repeating-conic-gradient(from 14deg,transparent 0 8deg,color-mix(in srgb,var(--cv-vinyl-second) 78%,transparent) 9deg 10deg,transparent 11deg 33deg,color-mix(in srgb,var(--cv-vinyl-third) 68%,transparent) 34deg 35deg,transparent 36deg 58deg);\n  background-size: 100% 100%,21% 25%,29% 31%,17% 19%,100% 100%;\n}\n/* Picture signifie un support illustré connu, sans inventer son illustration :\n   l'image locale du morceau reste la seule image imprimée par l'interface. */\n[data-cv-vinyl][data-cv-vinyl-finish=picture] {\n  --cv-vinyl-pattern: conic-gradient(from -15deg,var(--cv-vinyl-base),var(--cv-vinyl-second),var(--cv-vinyl-third),var(--cv-vinyl-base));\n}\n";
  const contexts = new Map(), cache = new Map(), queue = new Set(), inFlight = new Set();
  const finishes = new Set(['solid','transparent','marble','splatter','picture']);
  const attributes = ['data-cv-vinyl','data-cv-vinyl-source','data-cv-vinyl-finish','title'];
  const properties = ['--cv-vinyl-base','--cv-vinyl-second','--cv-vinyl-third','--cv-vinyl-shadow','--cv-vinyl-light'];
  let batchTimer = null, working = false;
  // Libellés (anglais via i18n.js) ; copie autonome (APK) sans i18n.js : français.
  const _tr = text => typeof global.tr === 'function' ? global.tr(text) : text;
  function apiClient() {
    try { return typeof API !== 'undefined' ? API : global.API; } catch (_) { return global.API; }
  }
  function normalize(value,depth=0) {
    const empty = {status:value?.status === 'pending' ? 'pending' : 'missing',colors:['#101114'],finish:'solid',source_url:'',edition:'',provider:''};
    if (!value || value.status !== 'found' || !Array.isArray(value.colors)) return empty;
    const colors = value.colors.filter(color => typeof color === 'string' && /^#[0-9a-f]{6}$/i.test(color)).slice(0,3);
    let source;
    try {
      source = new URL(value.source_url);
      if (source.protocol !== 'https:' || source.username || source.password || source.port ||
          !(/^(?:www\.)?musicbrainz\.org$/.test(source.hostname) && /^\/release\/[0-9a-f-]{36}\/?$/i.test(source.pathname) ||
            /^(?:www\.)?discogs\.com$/.test(source.hostname) && /^\/(?:[a-z]{2}\/)?release\/\d+(?:-[^/]*)?\/?$/i.test(source.pathname))) return empty;
    } catch (_) { return empty; }
    if (!colors.length) return empty;
    return {status:'found',colors,finish:finishes.has(value.finish) ? value.finish : 'solid',
      source_url:source.href,edition:String(value.edition || '').slice(0,180),
      provider:/discogs\.com$/.test(source.hostname) ? 'Discogs' : 'MusicBrainz',
      media_type:['vinyl','cd'].includes(value.media_type)?value.media_type:'unknown',
      physical_version:Number(value.physical_version||0),
      artwork:value.artwork||{},album:String(value.album||''),artist:String(value.artist||''),
      artwork_status:value.artwork_status||'',selected_format:value.selected_format||'',
      editions:depth?undefined:Object.fromEntries(['vinyl','cd'].filter(kind=>value.editions?.[kind]?.status==='found').map(kind=>[kind,normalize(value.editions[kind],1)]))};
  }
  function trackId(node) {
    const known=node.closest?.('[data-cv-track]')?.dataset.cvTrack;
    if(known&&/^[a-z0-9._:-]{1,160}$/i.test(known))return known;
    const image = node.querySelector('.music-vinyl-label img,.pip-cover,.mlc-vinyl-label img,img:not(.cv-edition-front):not(.cv-edition-medium)');
    const src = image?.getAttribute('src');
    if (!src) return '';
    try {
      const url = new URL(src,global.location.href);
      if (url.origin !== global.location.origin) return '';
      const match = /^\/api\/music\/cover\/([^/]+)$/.exec(url.pathname);
      if (!match) return '';
      const id = decodeURIComponent(match[1]);
      return id.length <= 160 && /^[a-z0-9._:-]+$/i.test(id) ? id : '';
    } catch (_) { return ''; }
  }
  function remember(node) {
    return {node,attrs:attributes.map(name => [name,node.getAttribute(name)]),
      props:properties.map(name => [name,node.style.getPropertyValue(name),node.style.getPropertyPriority(name)]),signature:''};
  }
  function restore(entry) {
    global.CvPhysicalEditions?.clear(entry.node);
    for (const [name,value] of entry.attrs) if (value == null) entry.node.removeAttribute(name); else entry.node.setAttribute(name,value);
    for (const [name,value,priority] of entry.props) if (value) entry.node.style.setProperty(name,value,priority); else entry.node.style.removeProperty(name);
  }
  function paint(entry, value) {
    const normalized=normalize(value),data=global.CvPhysicalEditions?.forNode(entry.node,normalized)||normalized,signature=JSON.stringify(data)+'|'+trackId(entry.node);
    if (entry.signature === signature) return;
    entry.signature = signature;
    const node = entry.node, colors = data.colors;
    global.CvPhysicalEditions?.paint(node,normalized);
    node.setAttribute('data-cv-vinyl',data.status);
    node.setAttribute('data-cv-vinyl-finish',data.finish);
    node.style.setProperty(properties[0],colors[0]);
    node.style.setProperty(properties[1],colors[1] || colors[0]);
    node.style.setProperty(properties[2],colors[2] || colors[1] || colors[0]);
    node.style.setProperty(properties[3],'#07090c');
    node.style.setProperty(properties[4],'#f5f7fa');
    if (data.source_url) {
      node.setAttribute('data-cv-vinyl-source',data.source_url);
      node.setAttribute('title',(data.media_type==='cd'?_tr('Édition CD repérée'):_tr('Édition vinyle repérée')) + (data.edition ? ' · ' + data.edition : '') + ' — ' + data.provider);
    } else {
      node.removeAttribute('data-cv-vinyl-source');
      const original = entry.attrs.find(pair => pair[0] === 'title')[1];
      if (original == null) node.removeAttribute('title'); else node.setAttribute('title',original);
    }
  }
  function visible(node) {
    try { return node.isConnected && node.ownerDocument.visibilityState !== 'hidden' && node.getClientRects().length > 0; }
    catch (_) { return false; }
  }
  function put(id,data,ttl) {
    cache.delete(id); cache.set(id,{data,until:Date.now()+ttl});
    while (cache.size > 2048) cache.delete(cache.keys().next().value);
  }
  function enqueue(id) {
    if (!id || inFlight.has(id)) return;
    const hit = cache.get(id);
    if (hit && hit.until > Date.now()) return;
    if (queue.size < 512) queue.add(id);
    if (batchTimer == null && !working) batchTimer = global.setTimeout(requestBatch,70);
  }
  async function requestBatch() {
    batchTimer = null;
    if (working || !queue.size) return;
    const ids = [...queue].slice(0,64); ids.forEach(id => { queue.delete(id); inFlight.add(id); }); working = true;
    try {
      const tracks=ids.filter(id=>!id.startsWith('@')),keys=ids.filter(id=>id.startsWith('@')).map(id=>id.slice(1));
      const path = '/api/music/vinyl-appearance?ids=' + encodeURIComponent(tracks.join(','))+(keys.length?'&keys='+encodeURIComponent(keys.join(',')):'');
      let result;
      const abort = new global.AbortController(), timer = global.setTimeout(() => abort.abort(),8000);
      try {
        const api = apiClient();
        const response = await global.fetch((api?.BASE || '') + path,{
          headers:api?._headers?.() || {},credentials:'same-origin',signal:abort.signal});
        if (!response.ok) throw new Error('vinyl lookup');
        result = await response.json();
      } finally { global.clearTimeout(timer); }
      const changed=[];
      for (const id of ids) {
        const data = normalize(id.startsWith('@')?result?.albums?.[id.slice(1)]:result?.items?.[id]);
        put(id,data,data.status === 'pending'||data.artwork_status==='pending'||data.physical_version<2 ? 25000 : 3600000);
        changed.push(...(id.startsWith('@')?global.CvPhysicalEditions?.acceptAlbum(id.slice(1),data)||[]:global.CvPhysicalEditions?.accept(id,data)||[]));
      }
      if(changed.length)global.document.dispatchEvent(new global.CustomEvent('cv:physical-editions',{detail:{keys:[...new Set(changed)]}}));
    } catch (_) { ids.forEach(id => put(id,{status:'pending'},60000)); }
    finally {
      ids.forEach(id => inFlight.delete(id)); working = false;
      for (const ctx of contexts.values()) schedule(ctx);
      if (queue.size && batchTimer == null) batchTimer = global.setTimeout(requestBatch,100);
    }
  }
  function scan(ctx) {
    ctx.scanTimer = null;
    if (!contexts.has(ctx.doc) || ctx.doc.defaultView?.closed) return;
    const seen = new Set(); let pending = false;
    // Fluidité : toutes les lectures de mise en page AVANT les écritures de paint().
    // Les alterner forçait un recalcul complet de la page par disque (~300 ms au démarrage).
    const records = [...ctx.doc.querySelectorAll(SELECTOR)], shown = new Map(records.map(r => [r, visible(r)]));
    for (const record of records) {
      const node = record.querySelector('.music-vinyl-rotor') || record;
      if (seen.has(node)) continue;
      seen.add(node);
      let entry = ctx.entries.get(node);
      if (!entry) { entry = remember(node); ctx.entries.set(node,entry); }
      const albumKey=record.closest?.('[data-cv-album]')?.dataset.cvAlbum,id = albumKey?'@'+albumKey:trackId(record), hit = cache.get(id),album=global.CvPhysicalEditions?.album(record);
      const data=id&&hit?.until>Date.now()&&hit.data.status!=='pending'?hit.data:album||{status:id?'pending':'missing'};
      paint(entry,data);
    if (id && shown.get(record)) {
        enqueue(id);
        if (!hit || hit.until <= Date.now() || hit.data.status === 'pending'||hit.data.artwork_status==='pending'||hit.data.physical_version<2) pending = true;
      }
    }
    for (const [node,entry] of ctx.entries) if (!seen.has(node)) { restore(entry); ctx.entries.delete(node); }
    global.clearTimeout(ctx.pollTimer); ctx.pollTimer = null;
    if (pending && ctx.doc.visibilityState !== 'hidden') ctx.pollTimer = global.setTimeout(() => schedule(ctx),30000);
  }
  function schedule(ctx) {
    if (ctx.scanTimer == null && contexts.has(ctx.doc)) ctx.scanTimer = global.setTimeout(() => scan(ctx),40);
  }
  function relevant(records) {
    for (const record of records) {
      if (record.type === 'attributes') {
        if (record.attributeName === 'src' && record.target.closest(SELECTOR)) return true;
        if (/^(?:view-home|view-music|pip-root|pip-pane-cover)$/.test(record.target.id || '')) return true;
      } else for (const node of [...record.addedNodes,...record.removedNodes]) {
        if (node.nodeType === 1 && (node.matches(SELECTOR) || node.querySelector(SELECTOR) || node.tagName === 'IMG' && node.closest(SELECTOR))) return true;
      }
    }
    return false;
  }
  function observe(doc = global.document) {
    if (!doc?.documentElement) return null;
    if (contexts.has(doc)) { schedule(contexts.get(doc)); return contexts.get(doc).handle; }
    global.CvPhysicalEditions?.observe(doc);
    let injected = null;
    if (!doc.getElementById(STYLE_ID)) {
      injected = doc.createElement('style'); injected.id = STYLE_ID; injected.textContent = CSS;
      (doc.head || doc.documentElement).appendChild(injected);
    }
    const ctx = {doc,injected,entries:new Map(),scanTimer:null,pollTimer:null};
    ctx.observer = new global.MutationObserver(records => { if (relevant(records)) schedule(ctx); });
    ctx.observer.observe(doc.documentElement,{subtree:true,childList:true,attributes:true,attributeFilter:['src','class','hidden','data-theme','data-tab']});
    ctx.wake = () => schedule(ctx); ctx.close = () => release(doc);
    doc.addEventListener('visibilitychange',ctx.wake); doc.defaultView?.addEventListener('pagehide',ctx.close);
    ctx.handle = Object.freeze({refresh:ctx.wake,destroy:ctx.close});
    contexts.set(doc,ctx); scan(ctx); return ctx.handle;
  }
  function release(doc) {
    const ctx = contexts.get(doc); if (!ctx) return;
    contexts.delete(doc); ctx.observer.disconnect(); global.clearTimeout(ctx.scanTimer); global.clearTimeout(ctx.pollTimer);
    doc.removeEventListener('visibilitychange',ctx.wake); doc.defaultView?.removeEventListener('pagehide',ctx.close);
    for (const entry of ctx.entries.values()) restore(entry);
    ctx.entries.clear(); ctx.injected?.remove();
    global.CvPhysicalEditions?.release(doc);
    if (!contexts.size) { global.clearTimeout(batchTimer); batchTimer = null; queue.clear(); }
  }
  global.CvVinylAppearance = Object.freeze({observe,release,normalize,trackId,css:() => CSS,refresh(){for(const ctx of contexts.values())schedule(ctx);},
    rememberAlbums(rows){global.CvPhysicalEditions?.remember(rows);for(const row of rows||[])if(row.key&&row.physical){const id='@'+row.key,data=normalize(row.physical);if(data.status==='found'||cache.get(id)?.data.status!=='found')put(id,data,data.artwork_status==='pending'||data.physical_version<2?25000:3600000);}for(const ctx of contexts.values())schedule(ctx);}});
  if (global.document?.readyState === 'loading') global.document.addEventListener('DOMContentLoaded',() => observe(),{once:true});
  else if (global.document) observe();
})(window);
