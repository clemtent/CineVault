/* Broadcaster-owned players only. No stream extraction, DRM proxy or frame-policy override. */
(function (global) {
  "use strict";
  const TQ = "https://players.brightcove.net/6150020952001/R35LpOeJ4_default/index.html?videoId=6391088380112";
  const LCP = "https://geo.dailymotion.com/player/xysxo.html?video=xgepjr&autoPlay=1";
  let active = null, generation = 0;

  function siteUrl(value) {
    try { const u = new URL(String(value)); return u.protocol === "https:" && !u.username && !u.password ? u.href : ""; }
    catch (_) { return ""; }
  }
  function source(channel) {
    if (!channel || typeof channel !== "object") return null;
    if (typeof channel.id === 'string' && siteUrl(channel.official_url) && typeof global.cinevaultDesktop?.openTv === 'function') {
      return {native:true,id:channel.id,broadcaster:channel.name||tr('TV en direct')};
    }
    try {
      const u = new URL(String(channel.embed_url || ""));
      if (u.protocol !== "https:" || u.username || u.password || u.hash) return null;
      const keys = [...u.searchParams.keys()];
      if (u.origin === "https://players.brightcove.net" && u.pathname === "/6150020952001/R35LpOeJ4_default/index.html"
          && keys.length === 1 && keys[0] === "videoId" && u.searchParams.get("videoId") === "6391088380112") {
        return { url: TQ, drm: true, broadcaster: "Télé-Québec" };
      }
      if (u.origin === "https://geo.dailymotion.com" && u.pathname === "/player/xysxo.html"
          && keys.length === 2 && keys.includes("video") && keys.includes("autoPlay")
          && u.searchParams.get("video") === "xgepjr" && u.searchParams.get("autoPlay") === "1") {
        return { url: LCP, drm: false, broadcaster: "LCP" };
      }
    } catch (_) {}
    return null;
  }
  function canOpen(channel) { return !!source(channel); }

  async function drmSupport() {
    if (global.isSecureContext === false || !global.navigator || typeof navigator.requestMediaKeySystemAccess !== "function") return false;
    const config = [{ initDataTypes: ["cenc"], audioCapabilities: [{ contentType: 'audio/mp4; codecs="mp4a.40.2"' }],
      videoCapabilities: [{ contentType: 'video/mp4; codecs="avc1.42E01E"' }] }];
    const checks = ["com.widevine.alpha", "com.microsoft.playready.recommendation", "com.microsoft.playready"];
    // Standard browser capability query only: no license request, CDM installation or borrowed keys.
    const attempts = checks.map(key => Promise.resolve().then(() => navigator.requestMediaKeySystemAccess(key, config)).then(() => true, () => false));
    attempts.push(Promise.resolve().then(() => navigator.requestMediaKeySystemAccess("com.apple.fps", [{ ...config[0], initDataTypes: ["sinf"] }])).then(() => true, () => false));
    const capable = new Promise(resolve => {
      let remaining = attempts.length;
      attempts.forEach(check => check.then(ok => { if (ok) resolve(true); else if (--remaining === 0) resolve(false); }));
    });
    let timeout;
    try {
      return await Promise.race([capable, new Promise(resolve => { timeout = setTimeout(() => resolve(false), 6000); })]);
    } finally { clearTimeout(timeout); }
  }
  function currentView() { try { return typeof App !== "undefined" ? App.view : ""; } catch (_) { return ""; } }
  function stopOtherPlayback() {
    // Starting a TV player takes audio focus; queues and saved music preferences stay intact.
    try { if (typeof Player !== "undefined" && Player && typeof Player.close === "function") Player.close(); } catch (_) {}
    try { const audio = document.getElementById("music-audio"); if (audio && !audio.paused) audio.pause(); } catch (_) {}
    try { if (global.Radio && typeof Radio.pause === "function") Radio.pause(); } catch (_) {}
    try { if (typeof pauseHero === "function") pauseHero(); } catch (_) {}
  }
  function focusable(panel) {
    return [...panel.querySelectorAll('button:not([disabled]), a[href], iframe, [tabindex="0"]')].filter(el => !el.hidden && !el.closest("[hidden]"));
  }
  function close() {
    const old = active; generation++; active = null;
    if (!old) return;
    if (old.observer) old.observer.disconnect();
    old.sizeObserver?.disconnect();old.statusUnsubscribe?.();
    if(old.resize){global.removeEventListener('resize',old.resize);document.removeEventListener('scroll',old.resize,true);}
    if(old.native)global.cinevaultDesktop?.closeTv().catch(()=>{});
    document.removeEventListener("keydown", old.keydown, true);
    document.removeEventListener("focusin", old.focusin, true);
    if (old.frame) { old.frame.src = "about:blank"; old.frame.remove(); old.frame = null; }
    try { if (typeof old.dialog.close === "function") old.dialog.close(); } catch (_) {}
    old.dialog.remove();
    const target = old.focus && old.focus.isConnected ? old.focus : document.getElementById("livetv-refresh");
    try { if (target && typeof target.focus === "function") target.focus({ preventScroll: true }); } catch (_) {}
  }
  async function open(channel, trigger) {
    const embed = source(channel), official = siteUrl(channel && channel.official_url);
    if (!embed || !official) return false;
    close(); const token = ++generation;
    const dialog = document.createElement("dialog"); dialog.className = "cv-official-tv";
    dialog.setAttribute("aria-labelledby", "cv-official-tv-title"); dialog.setAttribute("aria-describedby", "cv-official-tv-note");
    dialog.innerHTML = `<div class="cv-official-tv__header"><div><span class="cv-official-tv__eyebrow">${tr("TV en direct · Lecteur officiel")}</span><h2 id="cv-official-tv-title" data-no-tr></h2></div><button type="button" class="cv-official-tv__close" aria-label="${tr("Fermer le lecteur")}">×</button></div>
      <div class="cv-official-tv__stage"><div class="cv-official-tv__message" role="status" aria-live="polite"><span class="cv-official-tv__symbol" aria-hidden="true">▻</span><h3></h3><p></p></div></div>
      <div class="cv-official-tv__footer"><p id="cv-official-tv-note"></p><a class="cv-official-tv__site" target="_blank" rel="noopener noreferrer">${tr("Ouvrir le site officiel ↗")}</a></div>`;
    dialog.querySelector("h2").textContent = String(channel.name || embed.broadcaster);
    const link = dialog.querySelector("a"); link.href = official;
    link.setAttribute("aria-label", tr("Ouvrir {name} sur son site officiel dans le navigateur", { name: channel.name || embed.broadcaster }));
    const message = dialog.querySelector(".cv-official-tv__message"), note = dialog.querySelector("#cv-official-tv-note");
    const heading = message.querySelector("h3"), text = message.querySelector("p");
    heading.textContent = embed.drm ? tr("Vérification du lecteur sécurisé…") : tr("Chargement du lecteur officiel…");
    text.textContent = embed.drm ? tr("Le direct de Télé-Québec utilise la protection vidéo de son diffuseur.") : tr("La lecture reste assurée par le diffuseur.");
    note.textContent = embed.drm ? tr("Télé-Québec est disponible au Canada. Certains programmes peuvent être absents du direct en ligne.") : tr("La disponibilité du programme dépend du diffuseur et de votre pays.");
    const entry = { dialog, frame: null, focus: trigger || document.activeElement, view: currentView(), observer: null };
    entry.keydown = event => {
      if (event.key === "Escape") { event.preventDefault(); event.stopPropagation(); close(); return; }
      if (event.key !== "Tab") return;
      const items = focusable(dialog), first = items[0], last = items[items.length - 1];
      if (!first) { event.preventDefault(); return; }
      if (event.shiftKey && (document.activeElement === first || !dialog.contains(document.activeElement))) { event.preventDefault(); last.focus(); }
      else if (!event.shiftKey && (document.activeElement === last || !dialog.contains(document.activeElement))) { event.preventDefault(); first.focus(); }
    };
    entry.focusin = event => { if (active === entry && !dialog.contains(event.target)) dialog.querySelector("button").focus(); };
    active = entry;
    document.body.appendChild(dialog);
    document.addEventListener("keydown", entry.keydown, true); document.addEventListener("focusin", entry.focusin, true);
    dialog.querySelector("button").addEventListener("click", close);
    dialog.addEventListener("cancel", event => { event.preventDefault(); close(); });
    dialog.addEventListener("click", event => {
      if (event.target !== dialog) return;
      const r = dialog.getBoundingClientRect();
      if (event.clientX < r.left || event.clientX > r.right || event.clientY < r.top || event.clientY > r.bottom) close();
    });
    try { dialog.showModal(); } catch (_) { dialog.setAttribute("open", ""); dialog.setAttribute("aria-modal", "true"); }
    dialog.querySelector("button").focus();
    if (typeof MutationObserver !== "undefined") {
      const views = document.getElementById("views-wrap");
      if (views) { entry.observer = new MutationObserver(() => { if (active === entry && currentView() !== entry.view) close(); }); entry.observer.observe(views, { attributes: true, attributeFilter: ["class"], subtree: true }); }
    }
    if (embed.native) {
      entry.native=true;dialog.classList.add('cv-official-tv--native');
      dialog.querySelector('.cv-official-tv__eyebrow').textContent=tr('TV en direct');
      heading.textContent=tr('Ouverture de la chaîne…');text.textContent=tr('Le lecteur se charge dans CinéVault.');
      note.textContent=channel.access==='subscription'?tr('Cette chaîne nécessite un abonnement auprès du diffuseur.'):channel.access==='free_account'?tr('Le diffuseur peut demander une connexion gratuite.'):tr('Le direct reste proposé par son diffuseur.');
      link.hidden=true;
      const stage=dialog.querySelector('.cv-official-tv__stage');
      const bounds=()=>{const r=stage.getBoundingClientRect();return{x:r.x,y:r.y,width:r.width,height:r.height};};
      entry.resize=()=>{if(active===entry)global.cinevaultDesktop.resizeTv(bounds()).catch(()=>{});};
      entry.statusUnsubscribe=global.cinevaultDesktop.onTvStatus?.(status=>{
        if(active!==entry)return;
        if(status.type==='close_requested'){close();return;}
        if(status.type==='fullscreen'){dialog.classList.toggle('cv-official-tv--expanded',!!status.active);entry.resize();return;}
        if(status.type==='navigation'&&status.ok){message.hidden=true;return;}
        if(status.type==='error'||status.type==='navigation'&&!status.ok){
          global.cinevaultDesktop.closeTv().catch(()=>{});message.hidden=false;
          heading.textContent=tr('Le diffuseur ne répond pas');text.textContent=tr('Ferme puis rouvre la chaîne pour réessayer.');
        }
      });
      try {
        stopOtherPlayback();
        const result=await global.cinevaultDesktop.openTv(embed.id,bounds());
        if(active!==entry||token!==generation)return false;
        if(!result?.ok)throw new Error(result?.error||'embedded_player_unavailable');
        message.hidden=true;
        entry.sizeObserver=new ResizeObserver(entry.resize);entry.sizeObserver.observe(stage);
        global.addEventListener('resize',entry.resize);document.addEventListener('scroll',entry.resize,true);
      } catch (_) {
        if(active===entry){heading.textContent=tr('Lecteur intégré indisponible');text.textContent=tr('Vérifie que Microsoft Edge WebView2 Runtime est installé, puis relance CinéVault. Aucun navigateur externe ne sera ouvert.');}
      }
      return true;
    }
    const supported = !embed.drm || await drmSupport();
    if (token !== generation || active !== entry) return false;
    if (!supported) {
      dialog.classList.add("cv-official-tv--browser");
      heading.textContent = tr("À regarder dans votre navigateur");
      text.textContent = tr("Ce lecteur nécessite une protection vidéo absente de cette fenêtre. Ouvrez le site officiel avec Edge, Chrome ou Safari pour regarder Télé-Québec.");
      if(global.cinevaultDesktop){heading.textContent=tr('Mise à jour de CinéVault nécessaire');text.textContent=tr('Installe la version Windows récente pour lire cette chaîne directement dans l’application.');link.hidden=true;}
      else link.classList.add("cv-official-tv__site--primary");
      return true;
    }
    stopOtherPlayback();
    const frame = document.createElement("iframe"); entry.frame = frame;
    frame.title = tr("{name} · Lecteur officiel en direct", { name: channel.name || embed.broadcaster });
    frame.allow = "autoplay; encrypted-media; fullscreen; picture-in-picture";
    frame.setAttribute("allowfullscreen", "");
    frame.setAttribute("sandbox", "allow-scripts allow-same-origin allow-forms allow-presentation");
    frame.referrerPolicy = "strict-origin-when-cross-origin";
    frame.addEventListener("load", () => { if (active === entry) message.hidden = true; });
    frame.addEventListener("error", () => { if (active !== entry) return; frame.hidden = true; message.hidden = false; heading.textContent = tr("Le lecteur ne peut pas être chargé"); text.textContent = tr("Vous pouvez poursuivre sur le site officiel du diffuseur."); });
    frame.src = embed.url;
    dialog.querySelector(".cv-official-tv__stage").appendChild(frame);
    return true;
  }
  global.addEventListener("hashchange", close); global.addEventListener("popstate", close); global.addEventListener("pagehide", close); global.addEventListener("cv:auth-expired", close);
  global.CvOfficialTvPlayer = { open, close, canOpen, source, siteUrl, drmSupport };
})(window);
