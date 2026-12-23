/* Home cinema: preserve the existing media rows and their actions, with one
   movable lounge for music, radios, presence and the personal recap. */
(function () {
  "use strict";
  const byId = id => document.getElementById(id);
  const escape = value => String(value ?? "").replace(/[&<>"']/g,c => ({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
  const user = () => { try { return typeof Auth !== "undefined" ? Auth.user : window.Auth?.user; } catch (_) { return null; } };
  let musicSeq = 0, musicAccount, musicAt = 0, musicPending = false;
  // « Reprendre » est une rangée comme les autres, sous la grande affiche.
  function resumeTarget() { return null; }
  function slide(index, previous, changed) {
    const hero = byId("hero"); if (!hero || !changed) return;
    const total = byId("hero-dots")?.children.length || 0;
    const forward = index === 0 && previous === total - 1 ? true
      : previous === 0 && index === total - 1 ? false : index >= previous;
    hero.dataset.slideDirection = forward ? "next" : "previous";
  }
  function detach() {
    const lounge = byId("home-lounge"), root = document.querySelector("#view-home .cv-home-content");
    if (lounge && root && lounge.parentElement !== root) root.appendChild(lounge);
  }
  function place() {
    const lounge = byId("home-lounge"), rows = byId("home-rows");
    if (!lounge || !rows || rows.querySelector(".cv-error")) return;
    const mainRows = [...rows.querySelectorAll(":scope > .cv-row:not(.ip-row):not(.is-skeleton), :scope > .cv-epbanners")];
    const anchor = mainRows[Math.min(2,mainRows.length - 1)];
    if (anchor) { if (anchor.nextElementSibling !== lounge) anchor.after(lounge); }
    else detach();
  }
  function greet() {
    const welcome = byId("home-welcome"); if (!welcome) return;
    const profile = user(), name = String(profile?.display_name || profile?.username || "").trim();
    const evening = new Date().getHours() >= 18 || new Date().getHours() < 5;
    welcome.textContent = name ? (evening ? tr("Bonsoir, {name}", {name}) : tr("Bonjour, {name}", {name})) : tr("Bienvenue dans ton cinéma");
  }
  function openMusic(mix) {
    if (typeof setView !== "function") return;
    setView("music");
    if (mix && window.Music?._openMix) Music._openMix(mix);
  }
  async function music() {
    const box = byId("home-music");
    if (!box || typeof API === "undefined" || !API.musicHome) return;
    const account = String(user()?.id ?? "guest");
    if (account === musicAccount && (musicPending || Date.now() - musicAt < 300000)) return;
    if (account !== musicAccount) { box.hidden = true; box.replaceChildren(); musicAt = 0; }
    musicAccount = account; musicPending = true;
    const seq = ++musicSeq;
    try {
      const data = await API.musicHome(); if (seq !== musicSeq) return;
      const seen = new Set(), covers = new Set();
      const selections = [...(data?.mixes || []),...(data?.daily_mixes || [])].filter(mix => {
        if (!mix || !mix.kind) return false;
        const key = mix.kind + ":" + String(mix.value || "");
        if (seen.has(key)) return false; seen.add(key); return true;
      }).slice(0,4);
      if (!selections.length) { box.hidden = true; musicAt = Date.now(); return; }
      box.innerHTML = `<header class="cv-home-panel-head"><div><span class="cv-home-overline">TA BANDE-SON</span><h2>À écouter</h2></div><button type="button" class="cv-home-more" data-home-music>Tout afficher <span aria-hidden="true">↗</span></button></header>
        <div class="cv-home-music-shelf"><div class="cv-home-music-track">${selections.map((mix,index) => {
          const info = window.Music?._mixInfo ? Music._mixInfo(mix) : mix;
          const ids = [...(mix.covers || []),mix.cover_id].filter(Boolean);
          const id = ids.find(value => !covers.has(value)) || ids[0]; if (id) covers.add(id);
          const title = info.label || mix.title || "Mix", subtitle = mix.subtitle || tr("Une sélection pour toi");
          const art = cover => `<span class="cv-home-album-placeholder">♪</span>${cover ? `<img src="${escape(API.musicCoverUrl(cover))}" alt="" loading="lazy" decoding="async">` : ""}`;
          return `<button type="button" class="cv-home-album" data-home-mix="${index}" aria-label="${escape(tr("Ouvrir la playlist {title}", {title}))}" title="${escape(title)}"><span class="cv-home-album-art" aria-hidden="true">${art(id)}<span class="cv-home-album-open"><svg viewBox="0 0 24 24" fill="currentColor"><path d="M8 5v14l11-7z"/></svg></span></span><strong>${escape(title)}</strong><span class="cv-home-album-sub">${escape(subtitle)}</span></button>`;
        }).join("")}</div></div>`;
      box.querySelector("[data-home-music]").onclick = () => openMusic();
      box.querySelectorAll("[data-home-mix]").forEach(button => button.onclick = () => openMusic(selections[+button.dataset.homeMix]));
      box.querySelectorAll("img").forEach(img => img.addEventListener("error",() => { img.hidden = true; }));
      box.hidden = false; musicAt = Date.now(); place();
    } catch (_) { if (seq === musicSeq) { box.hidden = true; musicAt = 0; } }
    finally { if (seq === musicSeq) musicPending = false; }
  }
  function refresh(force) { if(force)musicAt=0;greet(); place(); music(); }
  window.CvHome = {detach,place,refresh,resumeTarget,slide};
  if (document.readyState === "loading") document.addEventListener("DOMContentLoaded",() => { if (byId("view-home")?.classList.contains("active")) refresh(); },{once:true});
  else if (byId("view-home")?.classList.contains("active")) refresh();
})();
