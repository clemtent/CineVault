/* Three real PiP skins and their settings previews share this one DOM/CSS contract.
   CSS is authored in ../css/music-pip-themes.css and copied verbatim into THEMES_CSS.
   Keep those bytes identical when changing a skin. No remote font, image or script. */
(function () {
  'use strict';
  const list = Object.freeze([
    Object.freeze({ id: 'immersive', number: 2, label: 'Scène immersive', description: 'La pochette en plein cadre et une lumière assortie à chaque morceau.' }),
    Object.freeze({ id: 'clear', number: 3, label: 'Verre', description: 'Un verre sombre ou clair, des reflets de la pochette et une lecture nette.' }),
    Object.freeze({ id: 'vinyl', number: 4, label: 'Disques · Vinyle / CD', description: 'Le support s’adapte à l’édition répertoriée : vinyle ou CD, avec ses visuels disponibles.' })
  ]);
  function normalize(value) {
    if (value === 2 || value === '2' || value === 'immersive') return 'immersive';
    if (value === 4 || value === '4' || value === 'vinyl') return 'vinyl';
    return 'clear';
  }
  const icon = (path, extra = '') => `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true" ${extra}>${path}</svg>`;
  const volume = icon('<path d="m11 5-5 4H3v6h3l5 4zM15 8a6 6 0 0 1 0 8M18 5a10 10 0 0 1 0 14"/>');
  const queue = icon('<path d="M4 5h16M4 10h16M4 15h7"/><path d="m15 14 6 4-6 4z"/>');
  const play = '<svg viewBox="0 0 24 24" fill="currentColor" aria-hidden="true"><path d="M6 5h4v14H6zm8 0h4v14h-4z"/></svg>';
  function html() {
    return `<div class="pip-root" id="pip-root" data-theme="clear" data-color-mode="dark" data-music-motion="full" data-tab="cover">
      <div class="pip-bg" id="pip-bg"></div><div class="pip-veil"></div>
      <header class="pip-header">
        <span class="pip-brand pip-drag-label" id="pip-brand">${icon('<path d="M3 10v4M7 6v12M12 3v18M17 7v10M21 10v4"/>')}<span>CinéVault</span></span>
        <button type="button" class="pip-icon" id="pip-size-btn" aria-label="${tr('Réduire en barre compacte')}" title="${tr('Réduire en barre compacte')}" aria-pressed="false">${icon('<rect x="3" y="5" width="18" height="14" rx="2"/><path d="M7 15h10"/>')}</button>
        <button type="button" class="pip-icon" id="pip-appearance-btn" aria-label="${tr('Apparence du mini-lecteur')}" title="${tr('Apparence')}" aria-controls="pip-appearance-panel" aria-expanded="false">${icon('<path d="M12 3a9 9 0 1 0 0 18h1a2 2 0 0 0 1.4-3.4 1.5 1.5 0 0 1 1.1-2.6H17a4 4 0 0 0 4-4c0-4.4-4-8-9-8Z"/><circle cx="7.5" cy="10" r=".7"/><circle cx="10" cy="6.7" r=".7"/><circle cx="14.2" cy="6.7" r=".7"/><circle cx="17.3" cy="10" r=".7"/>')}</button>
        <button type="button" class="pip-icon" id="pip-close" aria-label="${tr('Fermer le mini-lecteur')}" title="${tr('Fermer le mini-lecteur')}">${icon('<path d="m6 6 12 12M6 18 18 6"/>')}</button>
      </header>
      <section class="pip-appearance" id="pip-appearance-panel" aria-label="${tr('Apparence du mini-lecteur')}" hidden>
        <div class="pip-appearance-heading"><strong>${tr('Apparence')}</strong><button type="button" class="pip-icon" id="pip-appearance-close" aria-label="${tr('Fermer l’apparence')}">${icon('<path d="m6 6 12 12M6 18 18 6"/>')}</button></div>
        <div class="pip-appearance-styles" role="group" aria-label="${tr('Style du mini-lecteur')}">${list.map(item => `<button type="button" data-pip-theme="${item.id}" aria-pressed="false"><span>${item.number}</span>${tr(item.label)}</button>`).join('')}</div>
        <div class="pip-appearance-color" role="group" aria-label="${tr('Ambiance du style Verre')}"><span>${tr('Style Verre')}</span><div><button type="button" data-pip-color-mode="dark" aria-pressed="true">${tr('Sombre')}</button><button type="button" data-pip-color-mode="light" aria-pressed="false">${tr('Clair')}</button></div></div>
        <div class="pip-appearance-color" role="group" aria-label="${tr('Animations musicales')}"><span>${tr('Animations musicales')}</span><div><button type="button" data-pip-lyrics-motion="full" aria-pressed="true">${tr('Complètes')}</button><button type="button" data-pip-lyrics-motion="auto" aria-pressed="false">Auto</button><button type="button" data-pip-lyrics-motion="reduced" aria-pressed="false">${tr('Réduites')}</button></div></div>
      </section>
      <div class="pip-stage">
        <div class="pip-pane" id="pip-pane-cover" role="region" aria-label="${tr('Pochette du titre')}">
          <div class="pip-art-frame" id="pip-art-frame">
            <div class="pip-vinyl-rotor" id="pip-vinyl-rotor">
              <img class="pip-cover" id="pip-cover" alt="">
              <div class="pip-cover-empty" id="pip-cover-empty" role="img" aria-label="${tr('Aucune pochette')}" hidden>${icon('<path d="M9 18V5l12-2v13"/><circle cx="6" cy="18" r="3"/><circle cx="18" cy="16" r="3"/>')}</div>
            </div>
            <svg class="pip-vinyl-ring" id="pip-vinyl-ring" viewBox="0 0 100 100" role="slider" tabindex="0" aria-label="${tr('Position dans la musique')}" aria-valuemin="0" aria-valuemax="100" aria-valuenow="0"><circle class="pip-vinyl-hit" cx="50" cy="50" r="49"/><circle cx="50" cy="50" r="49"/><circle class="pip-vinyl-progress" id="pip-vinyl-progress" cx="50" cy="50" r="49" pathLength="1"/></svg>
          </div>
        </div>
        <div class="pip-pane" id="pip-pane-lyrics" role="region" aria-label="${tr('Paroles du titre')}" hidden>
          <div class="pip-lyrics-bg" id="pip-lyrics-bg"></div>
          <div class="pip-lyrics-live" id="pip-lyrics-live" tabindex="0" aria-label="${tr('Paroles de la musique')}"></div>
          <button type="button" class="pip-follow" id="pip-follow" hidden>${tr('Suivre les paroles')}</button>
        </div>
        <div class="pip-pane pip-queue-pane" id="pip-pane-queue" role="region" aria-label="${tr('File de lecture')}" hidden><h2>${tr('Liste de lecture')}</h2><div class="pip-queue-list" id="pip-queue-list"></div></div>
      </div>
      <div class="pip-tabs" hidden>
        <button type="button" class="pip-tab" id="pip-tab-cover" aria-controls="pip-pane-cover">${icon('<rect x="3" y="3" width="18" height="18" rx="3"/><circle cx="8" cy="8" r="1"/><path d="m4 18 6-6 4 4 3-3 4 5"/>')}${tr('Pochette')}</button>
      </div>
      <footer class="pip-deck">
        <div class="pip-meta"><img class="pip-thumb" id="pip-thumb" alt=""><div class="pip-title" id="pip-title" data-no-tr>—</div><div class="pip-artist" id="pip-artist" data-no-tr>—</div></div>
        <div class="pip-control-row">
          <div class="pip-controls">
            <button type="button" class="pip-btn pip-shuffle" data-pip-action="shuffle" aria-label="${tr('Activer la lecture aléatoire')}" title="${tr('Lecture aléatoire')}" aria-pressed="false">${icon('<path d="M3 6h2c6 0 8 12 14 12h2M17 14l4 4-4 4M3 18h2c2 0 4-2 6-5m2-2c2-3 4-5 6-5h2M17 2l4 4-4 4"/>')}</button>
            <button type="button" class="pip-btn" id="pip-prev" aria-label="${tr('Précédent')}"><svg viewBox="0 0 24 24" fill="currentColor" aria-hidden="true"><path d="M5 5h3v14H5zm14 0v14L9 12z"/></svg></button>
            <button type="button" class="pip-btn pip-play" id="pip-play" aria-label="${tr('Pause')}">${play}</button>
            <button type="button" class="pip-btn" id="pip-next" aria-label="${tr('Suivant')}"><svg viewBox="0 0 24 24" fill="currentColor" aria-hidden="true"><path d="M16 5h3v14h-3zM5 5v14l10-7z"/></svg></button>
            <button type="button" class="pip-btn pip-repeat" data-pip-action="repeat" data-repeat-mode="0" aria-label="${tr('Répétition désactivée')}" title="${tr('Répétition désactivée')}" aria-pressed="false">${icon('<path d="m17 2 4 4-4 4M3 11V8a2 2 0 0 1 2-2h16M7 22l-4-4 4-4M21 13v3a2 2 0 0 1-2 2H3"/>')}</button>
          </div>
          <div class="pip-volume-row">
            <button type="button" class="pip-icon" id="pip-volume-btn" aria-label="${tr('Régler le volume')}" aria-expanded="false" aria-controls="pip-volume-popover" title="Volume">${volume}</button>
            <div class="pip-volume-popover" id="pip-volume-popover" role="group" aria-label="${tr('Réglage du volume')}" hidden>
              <output class="pip-volume-value" id="pip-volume-value" for="pip-volume">${tr('{n} %', { n: 100 })}</output>
              <div class="pip-volume-slider" id="pip-volume-slider"><span class="pip-volume-track" aria-hidden="true"></span><span class="pip-volume-thumb" aria-hidden="true"></span><input class="pip-seek pip-volume" id="pip-volume" type="range" min="0" max="1" step="0.01" value="1" aria-label="Volume" aria-orientation="vertical"></div>
              <button type="button" class="pip-icon" id="pip-mute" aria-label="${tr('Couper le son')}">${volume}</button>
            </div>
            <span id="pip-lyrics-status" class="pip-status" role="status"></span>
          </div>
          <div class="pip-view-controls" role="group" aria-label="${tr('Affichage du mini-lecteur')}">
            <button type="button" class="pip-icon pip-lyrics-toggle" id="pip-tab-lyrics" aria-label="${tr('Afficher les paroles')}" title="${tr('Afficher les paroles')}" aria-controls="pip-pane-lyrics" aria-pressed="false">${icon('<rect x="9" y="2" width="6" height="12" rx="3"/><path d="M5 10v2a7 7 0 0 0 14 0v-2M12 19v3M8 22h8"/>')}</button>
            <button type="button" class="pip-icon pip-bottom-queue" id="pip-tab-queue" aria-label="${tr('Afficher la file de lecture')}" title="${tr('File de lecture')}" aria-controls="pip-pane-queue" aria-pressed="false">${queue}</button>
          </div>
        </div>
        <div class="pip-progress-row"><span class="pip-time" id="pip-cur">0:00</span><input class="pip-seek" id="pip-seek" type="range" min="0" max="1" step="0.001" value="0" aria-label="${tr('Position dans la musique')}"><span class="pip-time" id="pip-tot">0:00</span></div>
      </footer>
    </div>`;
  }
  function apply(doc, value, colorMode = 'dark', musicMotion = window.CvMusicPiPPreference?.getLyricsMotion?.() || 'full') {
    const id = normalize(value), root = doc && doc.getElementById('pip-root');
    if (!root) return id;
    root.dataset.theme = id;
    colorMode = colorMode === 'light' ? 'light' : 'dark';
    root.dataset.colorMode = colorMode;
    musicMotion = ['full', 'auto', 'reduced'].includes(musicMotion) ? musicMotion : 'full';
    root.dataset.musicMotion = window.CvMusicPiPPreference?.getAnimationsEnabled?.() === false ? 'reduced' : musicMotion;
    doc.documentElement.dataset.pipTheme = id;
    doc.documentElement.dataset.pipColorMode = colorMode;
    doc.documentElement.style.colorScheme = id === 'clear' ? colorMode : 'dark';
    for (const name of ['--pip-bg', '--pip-text', '--pip-muted', '--pip-accent']) root.style.removeProperty(name);
    root.querySelectorAll('[data-pip-theme]').forEach(button => button.setAttribute('aria-pressed', String(button.dataset.pipTheme === id)));
    root.querySelectorAll('[data-pip-color-mode]').forEach(button => button.setAttribute('aria-pressed', String(button.dataset.pipColorMode === colorMode)));
    root.querySelectorAll('[data-pip-lyrics-motion]').forEach(button => button.setAttribute('aria-pressed', String(button.dataset.pipLyricsMotion === musicMotion)));
    return id;
  }
  const DEMO_COVER = 'data:image/svg+xml;charset=utf-8,' + encodeURIComponent(`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 640 640"><defs><linearGradient id="a" x2=".8" y2="1"><stop stop-color="#d5d5b1"/><stop offset=".5" stop-color="#5b7464"/><stop offset="1" stop-color="#172e30"/></linearGradient><radialGradient id="b"><stop stop-color="#f3d69a" stop-opacity=".7"/><stop offset="1" stop-color="#e7bd78" stop-opacity="0"/></radialGradient><linearGradient id="c" x2="1" y2="1"><stop stop-color="#203d3b"/><stop offset="1" stop-color="#0c2229"/></linearGradient></defs><path fill="url(#a)" d="M0 0h640v640H0z"/><circle cx="448" cy="190" r="210" fill="url(#b)"/><circle cx="446" cy="194" r="79" fill="#e7d5a2"/><path d="M0 430Q130 340 278 413T640 380V640H0z" fill="#5e786b"/><path d="M0 508Q180 370 350 476T640 445V640H0z" fill="#365752"/><path d="M0 571Q150 443 336 530T640 518V640H0z" fill="url(#c)"/><path d="M104 0Q59 147 95 274M102 85Q154 36 205 56M88 151Q22 105 0 123M89 218Q149 166 197 195" fill="none" stroke="#284b40" stroke-width="8" opacity=".6"/><text x="43" y="73" font-family="Georgia,serif" font-size="25" fill="#f9f0d2" letter-spacing="8">ÉLOÏSE · ATLAS</text><text x="43" y="575" font-family="Georgia,serif" font-size="57" fill="#fff4d4">Nuit bleue</text><text x="46" y="607" font-family="sans-serif" font-size="13" fill="#d6e0c7" letter-spacing="6">LÀ OÙ TOUT COMMENCE</text></svg>`);
  function safeCover(value) {
    if (!value || typeof value !== 'string') return DEMO_COVER;
    try {
      const url = new URL(value, location.href);
      if ((url.protocol === 'data:' && /^data:image\/(?:png|jpe?g|webp|svg\+xml)[;,]/i.test(value)) || url.protocol === 'blob:' || url.origin === location.origin) return url.href;
    } catch (_) {}
    return DEMO_COVER;
  }
  function previewDocument(value, view, coverUrl, colorMode = 'dark', musicMotion = 'full') {
    const id = normalize(value), mode = ['lyrics', 'queue'].includes(view) ? view : 'cover';
    const doc = document.implementation.createHTMLDocument(tr('Aperçu — {label}', { label: tr(list.find(item => item.id === id).label) }));
    doc.documentElement.lang = window.cvI18n?.lang || 'fr';
    const meta = doc.createElement('meta'); meta.name = 'viewport'; meta.content = 'width=device-width,initial-scale=1'; doc.head.appendChild(meta);
    const style = doc.createElement('style'); style.textContent = THEMES_CSS; doc.head.appendChild(style);
    doc.body.innerHTML = html();
    apply(doc, id, colorMode, musicMotion);
    const get = name => doc.getElementById(name), cover = safeCover(coverUrl), root = get('pip-root');
    root.dataset.tab = mode; root.dataset.playing = 'true'; root.style.setProperty('--pip-progress', '.34');
    root.style.setProperty('--pip-cover-accent', 'rgb(165,189,135)');
    get('pip-title').textContent = 'Là où tout commence'; get('pip-artist').textContent = 'Éloïse · Atlas';
    get('pip-cover').src = cover; get('pip-cover').alt = tr('Pochette de démonstration {title}', { title: 'Nuit bleue' }); get('pip-thumb').src = cover;
    get('pip-bg').style.backgroundImage = `url("${cover}")`;
    get('pip-tab-lyrics').hidden = false;
    get('pip-tab-lyrics').setAttribute('aria-pressed', String(mode === 'lyrics'));
    ['cover', 'lyrics', 'queue'].forEach(tab => { get('pip-pane-' + tab).hidden = tab !== mode; });
    get('pip-tab-queue').setAttribute('aria-pressed', String(mode === 'queue'));
    get('pip-cur').textContent = '1:12'; get('pip-tot').textContent = '3:32';
    get('pip-seek').value = '.34'; get('pip-seek').style.setProperty('--p', '34%');
    get('pip-seek').setAttribute('aria-valuetext', tr('1 minute 12 sur 3 minutes 32'));
    get('pip-vinyl-ring').setAttribute('aria-valuenow', '34'); get('pip-vinyl-ring').setAttribute('aria-valuetext', tr('1 minute 12 sur 3 minutes 32'));
    get('pip-volume').value = '.78'; get('pip-volume').style.setProperty('--p', '78%'); get('pip-volume-value').textContent = tr('{n} %', { n: 78 });
    get('pip-volume-slider').style.setProperty('--pip-volume', '.78'); get('pip-volume-slider').style.setProperty('--p', '78%');
    get('pip-lyrics-live').dataset.mode = 'demo';
    get('pip-lyrics-live').innerHTML = '<p class="pip-lyric-line">Tout semble plus léger</p><p class="pip-lyric-line active" aria-current="true">Quand la musique<br>nous emporte</p><p class="pip-lyric-line">Le temps peut attendre</p>';
    ['Là où tout commence', 'Sous le même ciel', 'Les heures dorées', 'Encore un instant'].forEach((title, index) => {
      const row = doc.createElement('button'); row.type = 'button'; row.className = 'pip-queue-track' + (index === 0 ? ' is-current' : ''); row.dataset.pipQueue = index;
      const image = doc.createElement('img'); image.src = cover; image.alt = ''; row.appendChild(image);
      const copy = doc.createElement('span'); copy.className = 'pip-queue-copy'; const name = doc.createElement('strong'); name.textContent = title; const artist = doc.createElement('small'); artist.textContent = 'Éloïse · Atlas'; copy.append(name, artist); row.appendChild(copy);
      const duration = doc.createElement('span'); duration.textContent = index ? '3:48' : '3:32'; row.appendChild(duration); get('pip-queue-list').appendChild(row);
    });
    return '<!doctype html>' + doc.documentElement.outerHTML;
  }
  const THEME_TOKENS = String.raw`:root{--pip-swatch-0:#f0eee4;--pip-swatch-1:#202624;--pip-swatch-2:#606a65;--pip-swatch-3:#536f67;--pip-swatch-4:rgba(255,255,255,.62);--pip-swatch-5:rgba(255,255,255,.6);--pip-swatch-6:rgba(255,255,255,.07);--pip-swatch-7:rgba(255,255,255,.7);--pip-swatch-8:rgba(245,243,232,.48);--pip-swatch-9:rgba(255,255,255,.68);--pip-swatch-10:rgba(29,35,27,.14);--pip-swatch-11:rgba(255,255,255,.2);--pip-swatch-12:rgba(0,0,0,.11);--pip-swatch-13:rgba(255,255,255,.18);--pip-swatch-14:rgba(0,0,0,.18);--pip-swatch-15:rgba(0,0,0,.15);--pip-swatch-16:#000;--pip-swatch-17:rgba(0,0,0,.14);--pip-swatch-18:#0b100e;--pip-swatch-19:#fff;--pip-swatch-20:#d0d5d0;--pip-swatch-21:#35d9ed;--pip-swatch-22:rgba(231,252,255,.32);--pip-swatch-23:rgba(4,10,9,.5);--pip-swatch-24:rgba(4,10,9,.95);--pip-swatch-25:rgba(3,9,7,.37);--pip-swatch-26:rgba(3,9,7,.38);--pip-swatch-27:rgba(3,9,7,.91);--pip-swatch-28:rgba(3,9,7,.98);--pip-swatch-29:rgba(0,0,0,.25);--pip-swatch-30:rgba(5,12,10,.4);--pip-swatch-31:#f6f5ef;--pip-swatch-32:#dbd9cb;--pip-swatch-33:rgba(255,255,255,.28);--pip-swatch-34:rgba(255,255,255,.75);--pip-swatch-35:rgba(255,255,255,.55);--pip-swatch-36:rgba(255,255,255,.8);--pip-swatch-37:rgba(255,255,255,.66);--pip-swatch-38:rgba(244,242,231,.4);--pip-swatch-39:rgba(255,255,255,.65);--pip-swatch-40:#343a36;--pip-swatch-41:#161b18;--pip-swatch-42:#f7f6ee;--pip-swatch-43:rgba(255,255,255,.85);--pip-swatch-44:rgba(34,42,34,.13);--pip-swatch-45:rgba(255,255,255,.67);--pip-swatch-46:#49665f;--pip-swatch-47:#10130d;--pip-swatch-48:#fff5df;--pip-swatch-49:#cac5b4;--pip-swatch-50:#dec795;--pip-swatch-51:rgba(225,207,152,.37);--pip-swatch-52:rgba(225,207,152,.07);--pip-swatch-53:rgba(255,242,199,.2);--pip-swatch-54:rgba(10,15,8,.58);--pip-swatch-55:rgba(11,14,7,.75);--pip-swatch-56:rgba(6,10,5,.93);--pip-swatch-57:rgba(245,227,180,.42);--pip-swatch-58:#12130f;--pip-swatch-59:#080a08;--pip-swatch-60:#20221c;--pip-swatch-61:rgba(0,0,0,.4);--pip-swatch-62:rgba(253,211,135,.35);--pip-swatch-63:rgba(253,211,135,.24);--pip-swatch-64:rgba(246,223,174,.6);--pip-swatch-65:#24291b;--pip-swatch-66:rgba(234,216,163,.65);--pip-swatch-67:rgba(9,11,7,.8);--pip-swatch-68:rgba(0,0,0,.35);--pip-swatch-69:rgba(21,24,13,.6);--pip-swatch-70:rgba(225,207,152,.4);--pip-swatch-71:#fff9ec;--pip-swatch-72:#efddbc;--pip-swatch-73:#161910;--pip-swatch-74:#fff7e4;--pip-size-0:clamp(12px,3.8vw,17px);--pip-size-1:clamp(17px,5.2vw,24px);--pip-size-2:clamp(11px,3.7vw,15px);--pip-size-3:10px;--pip-size-4:12px;--pip-size-5:clamp(21px,7.5vw,38px);--pip-size-6:clamp(18px,5.4vw,25px);--pip-size-7:13px;--pip-size-8:11px;--pip-size-9:clamp(14px,4.8vw,20px);--pip-size-10:clamp(10px,3.5vw,14px);--pip-size-11:20px;--pip-size-12:0;--pip-size-13:clamp(21px,6.1vw,30px);--pip-size-14:17px;--pip-size-15:14px;--pip-size-16:clamp(20px,6.3vw,29px);--pip-size-17:25px;--pip-size-18:30px;--pip-layer-0:-1;--pip-layer-1:3;--pip-layer-2:2;--pip-layer-3:4;}`;
  const THEMES_CSS = THEME_TOKENS + String.raw`/* Canonical PiP stylesheet. The identical rules are embedded in music-pip-themes.js after its palette tokens.
   When editing this file, regenerate its THEMES_CSS block; both renderers use css(). */
:root{color-scheme:light;--pip-bg:var(--pip-swatch-0);--pip-text:var(--pip-swatch-1);--pip-muted:var(--pip-swatch-2);--pip-accent:var(--pip-swatch-3);--pip-line:var(--pip-swatch-4)}
*,*::before,*::after{box-sizing:border-box}html,body{height:100%;margin:0}body{font-family:system-ui,-apple-system,'Segoe UI',sans-serif;color:var(--pip-text);background:var(--pip-bg);overflow:hidden}button,input{font:inherit}button{cursor:pointer}button:disabled,input:disabled{cursor:default;opacity:.45}button{color:inherit}button:focus-visible,input:focus-visible,[tabindex]:focus-visible{outline:2px solid var(--pip-accent);outline-offset:3px}svg{width:20px;height:20px;display:block;flex:none}button{touch-action:manipulation}img{display:block}
.pip-root{--pip-pad:clamp(16px,5vw,30px);--pip-radius:26px;position:relative;isolation:isolate;display:grid;grid-template-rows:30px minmax(0,1fr) auto;gap:16px;width:100%;height:100%;min-height:0;padding:var(--pip-pad);border:1px solid var(--pip-line);border-radius:var(--pip-radius);overflow:hidden;background:var(--pip-bg);box-shadow:inset 0 1px 0 var(--pip-swatch-5),inset 0 0 0 3px var(--pip-swatch-6);color:var(--pip-text)}
.pip-root::after{content:'';position:absolute;inset:0;border-radius:inherit;pointer-events:none;border:1px solid var(--pip-line);opacity:.55}
.pip-bg,.pip-veil{position:absolute;pointer-events:none;z-index:var(--pip-layer-0)}.pip-bg{inset:-48px;background-size:cover;background-position:center;filter:blur(38px) saturate(.8);opacity:.38;transform:scale(1.08)}.pip-veil{inset:0;background:linear-gradient(125deg,var(--pip-swatch-7),var(--pip-swatch-8) 55%,var(--pip-swatch-9))}
.pip-header{position:relative;grid-row:1;display:flex;align-items:center;gap:8px;min-width:0;z-index:var(--pip-layer-1)}.pip-brand{display:flex;align-items:center;gap:7px;margin-right:auto;font-size:var(--pip-size-0);font-weight:500;white-space:nowrap}.pip-brand svg{width:19px;height:19px}.pip-header .pip-icon{width:30px;height:30px}.pip-desktop .pip-header{-webkit-app-region:drag}.pip-desktop .pip-header button{-webkit-app-region:no-drag}
.pip-icon{display:grid;place-items:center;flex:none;width:34px;height:34px;padding:0;border:1px solid transparent;border-radius:50%;color:var(--pip-text);background:transparent;transition:background .18s ease,transform .18s ease}.pip-icon:hover,.pip-icon[aria-pressed=true],.pip-icon[aria-expanded=true]{background:color-mix(in srgb,var(--pip-text) 9%,transparent)}.pip-icon:active{transform:scale(.94)}
.pip-stage{position:relative;grid-row:2;min-height:0;container-type:size}.pip-pane{position:absolute;inset:0;display:flex;justify-content:center;align-items:center;min-width:0;min-height:0}.pip-art-frame{position:relative;display:grid;place-items:center;width:min(100cqw,100cqh);aspect-ratio:1;max-height:100%;border-radius:24px;isolation:isolate}.pip-cover,.pip-cover-empty{width:100%;height:100%;aspect-ratio:1;object-fit:cover;border-radius:inherit;border:1px solid var(--pip-line);box-shadow:0 12px 28px var(--pip-swatch-10)}.pip-cover-empty{display:grid;place-items:center;background:radial-gradient(ellipse at 30% 20%,color-mix(in srgb,var(--pip-accent) 32%,transparent),transparent 70%),var(--pip-bg);color:var(--pip-accent)}.pip-cover-empty svg{width:30%;height:30%}
.pip-vinyl-ring{display:none;position:absolute;inset:-6px;width:calc(100% + 12px);height:calc(100% + 12px);overflow:visible;transform:rotate(-90deg);pointer-events:auto;touch-action:none;cursor:pointer}.pip-vinyl-ring circle{fill:none;stroke:var(--pip-line);stroke-width:.45}.pip-vinyl-ring .pip-vinyl-hit{stroke:transparent;stroke-width:8;pointer-events:stroke}.pip-vinyl-ring .pip-vinyl-progress{stroke:var(--pip-accent);stroke-width:.8;stroke-linecap:round;stroke-dasharray:1;stroke-dashoffset:calc(1 - var(--pip-progress,0));transition:stroke-dashoffset .25s linear}
.pip-deck{grid-row:3;display:grid;grid-template-columns:minmax(0,1fr);gap:14px;min-width:0;z-index:var(--pip-layer-2);background:transparent;border:0;box-shadow:none}.pip-meta{display:grid;gap:3px;min-width:0;text-align:center}.pip-thumb{display:none;width:54px;height:54px;object-fit:cover;border:1px solid var(--pip-line);border-radius:12px}.pip-title{font-size:var(--pip-size-1);font-weight:650;line-height:1.25;letter-spacing:-.025em;display:-webkit-box;-webkit-box-orient:vertical;-webkit-line-clamp:2;overflow:hidden;overflow-wrap:anywhere}.pip-artist{font-size:var(--pip-size-2);line-height:1.4;color:var(--pip-muted);white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.pip-control-row{display:grid;grid-template-columns:minmax(0,1fr) auto minmax(0,1fr);align-items:center;gap:6px;min-width:0}.pip-controls{display:grid;grid-template-columns:36px 58px 36px;align-items:center;justify-content:center;gap:14px;grid-column:2;grid-row:1}.pip-btn{display:grid;place-items:center;width:36px;height:40px;padding:0;border:1px solid transparent;border-radius:50%;color:var(--pip-text);background:transparent;transition:background .18s ease,transform .18s ease}.pip-btn:hover{background:color-mix(in srgb,var(--pip-text) 9%,transparent)}.pip-btn:active{transform:scale(.94)}.pip-btn svg{width:23px;height:23px}.pip-play{width:58px;height:58px;color:var(--pip-bg);background:var(--pip-text);border-color:var(--pip-line);box-shadow:inset 0 1px 0 var(--pip-swatch-11),0 5px 18px var(--pip-swatch-12)}.pip-play:hover{background:color-mix(in srgb,var(--pip-text) 85%,var(--pip-accent))}.pip-play svg{width:25px;height:25px}.pip-bottom-queue{grid-column:3;grid-row:1;justify-self:end}.pip-shuffle{display:none}.pip-volume-row{position:relative;grid-column:1;grid-row:1;justify-self:start;z-index:var(--pip-layer-3)}.pip-volume-popover{position:absolute;left:50%;bottom:calc(100% + 10px);transform:translateX(-50%);width:52px;display:flex;flex-direction:column;align-items:center;gap:10px;padding:12px 7px 9px;border:1px solid var(--pip-line);border-radius:18px;color:var(--pip-text);background:color-mix(in srgb,var(--pip-bg) 96%,transparent);box-shadow:inset 0 1px var(--pip-swatch-13),0 10px 28px var(--pip-swatch-14)}.pip-volume-value{font-size:var(--pip-size-3);line-height:1.3;white-space:nowrap;font-variant-numeric:tabular-nums}.pip-volume-popover .pip-icon{width:26px;height:26px}.pip-volume-popover svg{width:18px;height:18px}.pip-status{display:none}
.pip-progress-row{display:grid;grid-template-columns:minmax(0,1fr) minmax(0,1fr);gap:7px 0;align-items:center;grid-row:2;min-width:0}.pip-time{font-size:var(--pip-size-3);color:var(--pip-muted);font-variant-numeric:tabular-nums;line-height:1.25}.pip-time:first-child{grid-row:2;grid-column:1}.pip-time:last-child{grid-row:2;grid-column:2;text-align:right}.pip-seek{--p:0%;min-width:0;width:100%;height:4px;margin:5px 0;-webkit-appearance:none;appearance:none;border:0;border-radius:999px;background:linear-gradient(90deg,var(--pip-accent) var(--p),color-mix(in srgb,var(--pip-text) 24%,transparent) var(--p));cursor:pointer;touch-action:none}.pip-progress-row>.pip-seek{grid-column:1/-1;grid-row:1}.pip-seek::-webkit-slider-thumb{-webkit-appearance:none;width:10px;height:10px;border:1px solid color-mix(in srgb,var(--pip-bg) 35%,transparent);border-radius:50%;background:var(--pip-accent);box-shadow:0 1px 4px var(--pip-swatch-15)}.pip-seek::-moz-range-thumb{width:10px;height:10px;border:0;border-radius:50%;background:var(--pip-accent)}.pip-volume{writing-mode:vertical-lr;direction:rtl;flex:none;width:25px;height:94px;margin:0;background:none}.pip-volume::-webkit-slider-runnable-track{width:5px;height:100%;border-radius:999px;background:linear-gradient(0deg,var(--pip-accent) var(--p),color-mix(in srgb,var(--pip-text) 20%,transparent) var(--p))}.pip-volume::-moz-range-track{width:5px;height:100%;border-radius:999px;background:linear-gradient(0deg,var(--pip-accent) var(--p),color-mix(in srgb,var(--pip-text) 20%,transparent) var(--p))}.pip-volume::-webkit-slider-thumb{width:12px;height:12px;margin:0;background:var(--pip-text)}.pip-volume::-moz-range-thumb{width:12px;height:12px;background:var(--pip-text)}
.pip-tabs{position:absolute;display:flex;align-items:center;gap:5px;z-index:var(--pip-layer-3);right:var(--pip-pad);bottom:14px;max-width:calc(100% - 2 * var(--pip-pad))}.pip-tab{display:flex;align-items:center;justify-content:center;gap:7px;min-height:30px;padding:5px 12px;border:1px solid var(--pip-line);border-radius:999px;color:var(--pip-text);background:color-mix(in srgb,var(--pip-bg) 63%,transparent);font-size:var(--pip-size-4);line-height:1.25;font-weight:500;white-space:nowrap}.pip-tab svg{width:15px;height:15px}.pip-tab--on{color:var(--pip-accent)}.pip-root[data-tab=cover] #pip-tab-cover,.pip-root:is([data-tab=lyrics],[data-tab=queue]) #pip-tab-lyrics{display:none}.pip-tabs:not(:has(.pip-tab:not([hidden]))){display:none}
.pip-lyrics-bg{display:none}.pip-lyrics-live{width:100%;height:100%;min-height:0;padding:0 3px;overflow-y:auto;overflow-x:hidden;overscroll-behavior:contain;scrollbar-width:none;mask-image:linear-gradient(transparent,var(--pip-swatch-16) 14%,var(--pip-swatch-16) 86%,transparent);-webkit-mask-image:linear-gradient(transparent,var(--pip-swatch-16) 14%,var(--pip-swatch-16) 86%,transparent)}.pip-lyrics-live::-webkit-scrollbar{display:none}.pip-lyrics-live[data-mode=synced]::before,.pip-lyrics-live[data-mode=synced]::after{content:'';display:block;height:42%}.pip-lyric-line{display:block;width:100%;margin:0;padding:13px 0;border:0;border-radius:8px;color:color-mix(in srgb,var(--pip-text) 40%,transparent);background:transparent;font-size:var(--pip-size-5);line-height:1.25;letter-spacing:-.025em;font-weight:500;text-align:left;overflow-wrap:anywhere;transition:color .3s ease}.pip-lyric-line.active{color:var(--pip-text);font-weight:720}.pip-lyric-line:hover{color:var(--pip-text)}.pip-lyrics-live[data-mode=plain]{padding-block:20px}.pip-lyrics-live[data-mode=plain] .pip-lyric-line{font-size:var(--pip-size-6);color:var(--pip-text);font-weight:500;line-height:1.5}.pip-lyrics-live[data-mode=demo]{display:flex;flex-direction:column;justify-content:center}.pip-lyrics-live[data-mode=empty]{display:grid;place-items:center;mask-image:none;-webkit-mask-image:none}.pip-lyrics-empty{max-width:240px;margin:auto;padding:20px;color:var(--pip-muted);font-size:var(--pip-size-7);line-height:1.6;text-align:center}.pip-lyrics-empty button{display:block;margin:12px auto 0;padding:8px 14px;border:1px solid var(--pip-line);border-radius:12px;background:color-mix(in srgb,var(--pip-text) 8%,transparent);color:var(--pip-text)}.pip-follow{position:absolute;left:50%;bottom:0;transform:translateX(-50%);padding:8px 12px;border:1px solid var(--pip-line);border-radius:999px;background:var(--pip-bg);color:var(--pip-text);white-space:nowrap;font-size:var(--pip-size-8);box-shadow:0 3px 16px var(--pip-swatch-17)}
.pip-root:is([data-tab=lyrics],[data-tab=queue]) .pip-stage{margin-top:84px}.pip-root:is([data-tab=lyrics],[data-tab=queue]) .pip-meta{position:absolute;left:var(--pip-pad);right:var(--pip-pad);top:calc(var(--pip-pad) + 47px);display:grid;grid-template-columns:54px minmax(0,1fr);grid-template-rows:auto auto;gap:1px 12px;min-height:54px;text-align:left}.pip-root:is([data-tab=lyrics],[data-tab=queue]) .pip-thumb{display:block;grid-column:1;grid-row:1/3}.pip-root:is([data-tab=lyrics],[data-tab=queue]) .pip-title{grid-column:2;grid-row:1;align-self:end;font-size:var(--pip-size-9);-webkit-line-clamp:2}.pip-root:is([data-tab=lyrics],[data-tab=queue]) .pip-artist{grid-column:2;grid-row:2;align-self:start;font-size:var(--pip-size-10)}.pip-root:is([data-tab=lyrics],[data-tab=queue]) .pip-deck{gap:10px}
.pip-queue-pane{display:flex;flex-direction:column;justify-content:flex-start;align-items:stretch;padding-top:6px;gap:12px}.pip-queue-pane h2{margin:0;font-size:var(--pip-size-11);font-weight:650;letter-spacing:-.025em}.pip-queue-list{min-height:0;overflow:auto;overscroll-behavior:contain;scrollbar-width:thin}.pip-queue-track{display:flex;align-items:center;gap:10px;width:100%;padding:10px 6px;border:1px solid transparent;border-radius:12px;text-align:left;background:transparent;color:var(--pip-text)}.pip-queue-track:hover{background:color-mix(in srgb,var(--pip-text) 7%,transparent)}.pip-queue-track.is-current{background:color-mix(in srgb,var(--pip-accent) 13%,transparent);border-color:color-mix(in srgb,var(--pip-accent) 28%,transparent)}.pip-queue-track img{width:42px;height:42px;flex:none;object-fit:cover;border-radius:8px}.pip-queue-copy{display:grid;gap:3px;min-width:0;flex:1}.pip-queue-copy strong{font-size:var(--pip-size-4);overflow:hidden;text-overflow:ellipsis;white-space:nowrap}.pip-queue-copy small{font-size:var(--pip-size-8);color:var(--pip-muted);overflow:hidden;text-overflow:ellipsis;white-space:nowrap}.pip-queue-track>span:last-child{font-size:var(--pip-size-3);color:var(--pip-muted)}
/* 2 — Full bleed artwork, a single uninterrupted stage. */
.pip-root[data-theme=immersive]{--pip-bg:var(--pip-swatch-18);--pip-text:var(--pip-swatch-19);--pip-muted:var(--pip-swatch-20);--pip-accent:var(--pip-swatch-21);--pip-line:var(--pip-swatch-22);padding-bottom:20px;border-radius:20px;background:var(--pip-swatch-18)}.pip-root[data-theme=immersive] .pip-bg{opacity:.65;filter:blur(30px) saturate(.75)}.pip-root[data-theme=immersive] .pip-veil{background:linear-gradient(180deg,var(--pip-swatch-23),var(--pip-swatch-23) 30%,var(--pip-swatch-24))}.pip-root[data-theme=immersive][data-tab=cover] .pip-stage{position:absolute;grid-area:auto;inset:0;z-index:var(--pip-layer-0)}.pip-root[data-theme=immersive][data-tab=cover] .pip-art-frame{width:100%;height:100%;max-height:none;aspect-ratio:auto;border-radius:0}.pip-root[data-theme=immersive][data-tab=cover] .pip-art-frame::after{content:'';position:absolute;inset:0;pointer-events:none;background:linear-gradient(180deg,var(--pip-swatch-25),transparent 24%,transparent 42%,var(--pip-swatch-26) 59%,var(--pip-swatch-27) 83%,var(--pip-swatch-28))}.pip-root[data-theme=immersive] .pip-cover{box-shadow:none;border:0;object-fit:cover}.pip-root[data-theme=immersive] .pip-meta{text-align:left;text-shadow:0 2px 10px var(--pip-swatch-29)}.pip-root[data-theme=immersive] .pip-control-row{grid-template-columns:30px minmax(0,1fr) 30px 30px;gap:6px}.pip-root[data-theme=immersive] .pip-shuffle{display:grid;grid-column:1;grid-row:1;width:30px}.pip-root[data-theme=immersive] .pip-volume-row{grid-column:3}.pip-root[data-theme=immersive] .pip-bottom-queue{grid-column:4;width:30px}.pip-root[data-theme=immersive] .pip-controls{gap:9px;grid-template-columns:30px 52px 30px}.pip-root[data-theme=immersive] .pip-play{width:52px;height:52px}.pip-root[data-theme=immersive] .pip-progress-row{grid-row:3}.pip-root[data-theme=immersive] .pip-tabs{top:var(--pip-pad);bottom:auto;right:calc(var(--pip-pad) + 76px)}.pip-root[data-theme=immersive] .pip-tab{min-height:27px;padding:4px 12px;font-size:var(--pip-size-8);background:var(--pip-swatch-30)}.pip-root[data-theme=immersive] .pip-brand{font-size:var(--pip-size-0);gap:6px}.pip-root[data-theme=immersive] .pip-brand svg{width:21px;height:21px}.pip-root[data-theme=immersive][data-tab=cover] .pip-title{font-size:var(--pip-size-13)}
/* 3 — Ivory glass, soft artwork reflections and graphite transport. */
.pip-root[data-theme=clear]{--pip-bg:var(--pip-swatch-0);--pip-text:var(--pip-swatch-1);--pip-muted:var(--pip-swatch-2);--pip-accent:var(--pip-swatch-3);--pip-line:var(--pip-swatch-7);padding-bottom:56px;background:linear-gradient(145deg,var(--pip-swatch-31),var(--pip-swatch-32));border-radius:27px;box-shadow:inset 0 1px 0 var(--pip-swatch-19),inset 0 0 0 3px var(--pip-swatch-33)}.pip-root[data-theme=clear]::before{content:'';position:absolute;inset:2px;pointer-events:none;border-radius:24px;box-shadow:inset 2px 0 5px var(--pip-swatch-34),inset -2px 0 4px var(--pip-swatch-35),inset 0 -2px 5px var(--pip-swatch-36)}.pip-root[data-theme=clear] .pip-bg{opacity:.25;filter:blur(36px) saturate(.6)}.pip-root[data-theme=clear] .pip-veil{background:linear-gradient(125deg,var(--pip-swatch-37),var(--pip-swatch-38) 60%,var(--pip-swatch-39))}.pip-root[data-theme=clear] .pip-play{background:linear-gradient(145deg,var(--pip-swatch-40),var(--pip-swatch-41));color:var(--pip-swatch-42);border-color:var(--pip-swatch-43);box-shadow:0 5px 20px var(--pip-swatch-44),inset 0 1px var(--pip-swatch-11)}.pip-root[data-theme=clear] .pip-tab{background:var(--pip-swatch-45);color:var(--pip-swatch-46);border-color:var(--pip-swatch-36)}.pip-root[data-theme=clear] .pip-brand svg{display:none}
/* 4 — A real layered record: concentric grooves, light reflections, centre label. */
.pip-root[data-theme=vinyl]{--pip-bg:var(--pip-swatch-47);--pip-text:var(--pip-swatch-48);--pip-muted:var(--pip-swatch-49);--pip-accent:var(--pip-swatch-50);--pip-line:var(--pip-swatch-51);padding-bottom:57px;border-radius:24px;background:var(--pip-swatch-47);box-shadow:inset 0 0 0 3px var(--pip-swatch-52),inset 0 1px var(--pip-swatch-53)}.pip-root[data-theme=vinyl] .pip-bg{opacity:.52;filter:blur(36px) saturate(.7)}.pip-root[data-theme=vinyl] .pip-veil{background:linear-gradient(140deg,var(--pip-swatch-54),var(--pip-swatch-55) 48%,var(--pip-swatch-56))}.pip-root[data-theme=vinyl] .pip-brand svg{display:none}.pip-root[data-theme=vinyl] .pip-art-frame{width:min(calc(100cqw - 16px),calc(100cqh - 16px));border:1px solid var(--pip-swatch-57);border-radius:50%;background:repeating-radial-gradient(circle at center,var(--pip-swatch-58) 0 1px,var(--pip-swatch-59) 1px 2px,var(--pip-swatch-60) 2px 2.5px,var(--pip-swatch-59) 2.5px 3.5px);box-shadow:0 8px 26px var(--pip-swatch-61),inset 0 0 0 5px var(--pip-swatch-59)}.pip-root[data-theme=vinyl] .pip-art-frame::before{content:'';position:absolute;inset:0;border-radius:50%;pointer-events:none;background:conic-gradient(from -30deg,transparent,var(--pip-swatch-62) 7%,transparent 16%,transparent 45%,var(--pip-swatch-63) 57%,transparent 68%);opacity:.8}.pip-root[data-theme=vinyl] .pip-art-frame::after{content:'';position:absolute;left:50%;top:50%;width:5px;height:5px;transform:translate(-50%,-50%);border-radius:50%;border:1px solid var(--pip-swatch-64);background:var(--pip-swatch-65);box-shadow:0 0 0 2px var(--pip-swatch-15);pointer-events:none}.pip-root[data-theme=vinyl] .pip-cover,.pip-root[data-theme=vinyl] .pip-cover-empty{position:absolute;inset:27%;width:46%;height:46%;border-radius:50%;object-fit:cover;border:2px solid var(--pip-swatch-66);box-shadow:0 0 0 4px var(--pip-swatch-67),0 4px 18px var(--pip-swatch-68)}.pip-root[data-theme=vinyl] .pip-vinyl-ring{display:block}.pip-root[data-theme=vinyl] .pip-thumb{border-radius:50%;border:1px solid var(--pip-accent)}.pip-root[data-theme=vinyl] .pip-tabs{bottom:16px}.pip-root[data-theme=vinyl] .pip-tab{background:var(--pip-swatch-69);border-color:var(--pip-swatch-70)}.pip-root[data-theme=vinyl] .pip-play{background:linear-gradient(145deg,var(--pip-swatch-71),var(--pip-swatch-72));color:var(--pip-swatch-73);border-color:var(--pip-swatch-74)}.pip-root[data-theme=vinyl] .pip-bottom-queue{grid-column:1;justify-self:start}.pip-root[data-theme=vinyl] .pip-volume-row{grid-column:3;justify-self:end}.pip-root[data-theme=vinyl][data-tab=cover] .pip-progress-row{grid-row:2}.pip-root[data-theme=vinyl][data-tab=cover] .pip-art-frame:focus-within{outline:2px solid var(--pip-accent);outline-offset:7px}
@media(max-height:460px){.pip-root{--pip-pad:14px;gap:10px;grid-template-rows:26px minmax(0,1fr) auto}.pip-header{height:26px}.pip-header .pip-icon{width:26px;height:26px}.pip-header svg{width:17px;height:17px}.pip-title{font-size:var(--pip-size-14);-webkit-line-clamp:2}.pip-artist{font-size:var(--pip-size-8)}.pip-deck{gap:8px}.pip-controls{grid-template-columns:30px 44px 30px;gap:9px}.pip-controls .pip-play{width:44px;height:44px}.pip-btn{width:30px;height:34px}.pip-control-row{gap:3px}.pip-root[data-theme=clear],.pip-root[data-theme=vinyl]{padding-bottom:48px}.pip-tabs{bottom:10px}.pip-tab{min-height:27px;font-size:var(--pip-size-8);padding:4px 10px}.pip-root:is([data-tab=lyrics],[data-tab=queue]) .pip-meta{top:calc(var(--pip-pad) + 35px);grid-template-columns:38px minmax(0,1fr);min-height:38px;gap:1px 9px}.pip-root:is([data-tab=lyrics],[data-tab=queue]) .pip-thumb{width:38px;height:38px;border-radius:9px}.pip-root:is([data-tab=lyrics],[data-tab=queue]) .pip-title{font-size:var(--pip-size-15)}.pip-root:is([data-tab=lyrics],[data-tab=queue]) .pip-artist{font-size:var(--pip-size-3)}.pip-root:is([data-tab=lyrics],[data-tab=queue]) .pip-stage{margin-top:56px}.pip-lyric-line{font-size:var(--pip-size-16);padding-block:9px}.pip-root[data-theme=immersive] .pip-play{width:44px;height:44px}.pip-root[data-theme=immersive] .pip-controls{grid-template-columns:26px 44px 26px;gap:5px}.pip-root[data-theme=immersive] .pip-control-row{grid-template-columns:25px minmax(0,1fr) 25px 25px;gap:3px}.pip-volume-popover{gap:6px;padding-block:8px}.pip-volume{height:75px}}
@media(min-width:500px) and (min-height:650px){.pip-root{gap:22px}.pip-root:is([data-tab=lyrics],[data-tab=queue]) .pip-meta{grid-template-columns:68px minmax(0,1fr);min-height:68px}.pip-root:is([data-tab=lyrics],[data-tab=queue]) .pip-thumb{width:68px;height:68px;border-radius:15px}.pip-root:is([data-tab=lyrics],[data-tab=queue]) .pip-stage{margin-top:104px}.pip-controls{grid-template-columns:42px 68px 42px;gap:23px}.pip-controls .pip-play{width:68px;height:68px}.pip-title{font-size:var(--pip-size-17)}.pip-artist{font-size:var(--pip-size-14)}.pip-time{font-size:var(--pip-size-4)}.pip-root[data-theme=immersive] .pip-controls{grid-template-columns:36px 64px 36px;gap:18px}.pip-root[data-theme=immersive] .pip-play{width:64px;height:64px}.pip-root[data-theme=immersive] .pip-title{font-size:var(--pip-size-18)}.pip-root[data-theme=immersive] .pip-brand{font-size:var(--pip-size-14);gap:7px}.pip-root[data-theme=immersive] .pip-tabs{right:calc(var(--pip-pad) + 82px)}}
@media(prefers-reduced-motion:reduce){.pip-root:not([data-music-motion=full]),.pip-root:not([data-music-motion=full]) *,.pip-root:not([data-music-motion=full]) *::before,.pip-root:not([data-music-motion=full]) *::after{animation:none;transition:none;scroll-behavior:auto}}.pip-reduce-motion *,.pip-root[data-music-motion=reduced],.pip-root[data-music-motion=reduced] *,.pip-root[data-music-motion=reduced] *::before,.pip-root[data-music-motion=reduced] *::after{animation:none;transition:none;scroll-behavior:auto}

.pip-root [hidden][hidden][hidden][hidden]{display:none}
html[data-pip-theme=immersive]{--pip-bg:var(--pip-swatch-18)}html[data-pip-theme=vinyl]{--pip-bg:var(--pip-swatch-47)}

@keyframes pipVinylTurn{from{rotate:0deg}to{rotate:360deg}}
.pip-vinyl-rotor{position:relative;width:100%;height:100%;min-width:0;min-height:0;border-radius:inherit}
/* Grooves, directional reflections and artwork are a single rotating record; the frame and seek ring stay still. */
.pip-root[data-theme=vinyl] .pip-vinyl-rotor{position:absolute;inset:0;border-radius:50%;overflow:hidden;isolation:isolate;background:repeating-radial-gradient(circle at center,var(--pip-swatch-58) 0 1px,var(--pip-swatch-59) 1px 2px,var(--pip-swatch-60) 2px 2.5px,var(--pip-swatch-59) 2.5px 3.5px);box-shadow:inset 0 0 0 5px var(--pip-swatch-59);animation:pipVinylTurn 30s linear infinite;animation-play-state:paused;transform-origin:center}
.pip-root[data-theme=vinyl] .pip-vinyl-rotor::before{content:'';position:absolute;inset:0;border-radius:inherit;pointer-events:none;background:radial-gradient(ellipse at 27% 16%,var(--pip-swatch-13),transparent 42%),conic-gradient(from -33deg,transparent 0 3%,color-mix(in srgb,var(--pip-accent) 32%,transparent) 9%,var(--pip-swatch-62) 12%,transparent 21% 47%,var(--pip-swatch-63) 56%,transparent 65% 85%,color-mix(in srgb,var(--pip-accent) 13%,transparent) 91%,transparent 98%);opacity:.9}
.pip-root[data-theme=vinyl] .pip-vinyl-rotor::after{content:'';position:absolute;left:49.7%;top:5%;width:.6%;height:12%;pointer-events:none;border-radius:50%;background:linear-gradient(var(--pip-swatch-57),transparent);opacity:.55}
.pip-root[data-theme=vinyl] .pip-cover,.pip-root[data-theme=vinyl] .pip-cover-empty{inset:25%;width:50%;height:50%}
.pip-root[data-theme=vinyl][data-tab=cover][data-playing=true] .pip-vinyl-rotor{animation-play-state:running}
@media(prefers-reduced-motion:reduce){.pip-root:not([data-music-motion=full])[data-theme=vinyl] .pip-vinyl-rotor{animation:none;transform:none}}
.pip-reduce-motion .pip-root[data-theme=vinyl] .pip-vinyl-rotor{animation:none;transform:none}

/* Artwork is the single colour source in every view. Geometry stays square; discs and controls remain circular. */
.pip-root[data-theme]{--pip-accent:var(--pip-cover-accent,var(--pip-swatch-21));border-radius:0}
.pip-root[data-theme]::before,.pip-root[data-theme]::after{border-radius:0}
.pip-root:not([data-theme=vinyl]) .pip-art-frame,.pip-root:not([data-theme=vinyl]) .pip-cover,.pip-root:not([data-theme=vinyl]) .pip-cover-empty,
.pip-root[data-theme] .pip-thumb,.pip-root[data-theme] .pip-tab,.pip-volume-popover,.pip-queue-track,.pip-queue-track img,.pip-lyric-line,.pip-lyrics-empty button,.pip-follow{border-radius:0}
.pip-root[data-theme] .pip-veil{background:radial-gradient(ellipse at 8% 0%,color-mix(in srgb,var(--pip-accent) 34%,transparent),transparent 72%),linear-gradient(145deg,color-mix(in srgb,var(--pip-bg) 42%,transparent),var(--pip-bg))}
.pip-root[data-theme] .pip-bg{opacity:.42;filter:blur(38px) saturate(1.1)}
.pip-root[data-theme=clear][data-color-mode=light] .pip-veil{background:radial-gradient(ellipse at 5% 5%,color-mix(in srgb,var(--pip-accent) 25%,transparent),transparent 75%),linear-gradient(125deg,var(--pip-swatch-37),var(--pip-swatch-38) 60%,var(--pip-swatch-39))}
html[data-pip-theme=clear][data-pip-color-mode=dark],.pip-root[data-theme=clear][data-color-mode=dark]{--pip-bg:var(--pip-swatch-18);--pip-text:var(--pip-swatch-19);--pip-muted:var(--pip-swatch-20);--pip-line:var(--pip-swatch-22);color-scheme:dark}
.pip-root[data-theme=clear][data-color-mode=dark]{background:color-mix(in srgb,var(--pip-accent) 8%,var(--pip-bg));box-shadow:inset 0 1px 0 var(--pip-swatch-13),inset 0 0 0 3px var(--pip-swatch-6)}
.pip-root[data-theme=clear][data-color-mode=dark]::before{box-shadow:inset 1px 0 3px var(--pip-swatch-13),inset -1px 0 3px var(--pip-swatch-6)}
.pip-root[data-theme=clear][data-color-mode=dark] .pip-play{background:var(--pip-swatch-19);color:var(--pip-swatch-18);border-color:var(--pip-line)}
.pip-root[data-theme=clear][data-color-mode=dark] .pip-tab{background:color-mix(in srgb,var(--pip-bg) 75%,transparent);color:var(--pip-text);border-color:var(--pip-line)}
/* The native range owns input and accessibility. Its visible track/thumb share an exact centre and travel distance. */
.pip-volume-slider{--pip-volume:1;--p:100%;--pip-volume-travel:82px;position:relative;flex:none;width:26px;height:94px}
.pip-volume-track{position:absolute;top:6px;bottom:6px;left:50%;width:5px;transform:translateX(-50%);border-radius:999px;background:linear-gradient(0deg,var(--pip-accent) var(--p),color-mix(in srgb,var(--pip-text) 20%,transparent) var(--p));pointer-events:none}
.pip-volume-thumb{position:absolute;top:0;left:50%;width:12px;height:12px;border-radius:50%;background:var(--pip-text);box-shadow:0 1px 4px var(--pip-swatch-15);transform:translate(-50%,calc((1 - var(--pip-volume)) * var(--pip-volume-travel)));pointer-events:none}
.pip-volume-slider .pip-volume{position:absolute;inset:0;width:100%;height:100%;margin:0;opacity:0;writing-mode:vertical-lr;direction:rtl;cursor:pointer;z-index:1}
.pip-volume-slider:focus-within .pip-volume-thumb{outline:2px solid var(--pip-accent);outline-offset:3px}
.pip-appearance{position:absolute;top:calc(var(--pip-pad) + 40px);left:var(--pip-pad);right:var(--pip-pad);z-index:calc(var(--pip-layer-3) + 2);max-height:calc(100% - 90px);overflow:auto;padding:14px;border:1px solid var(--pip-line);background:color-mix(in srgb,var(--pip-bg) 98%,transparent);box-shadow:0 15px 45px var(--pip-swatch-61)}
.pip-appearance-heading{display:flex;align-items:center;justify-content:space-between;gap:10px;margin-bottom:10px;font-size:var(--pip-size-9)}
.pip-appearance-heading .pip-icon{width:28px;height:28px}
.pip-appearance-styles{display:grid;gap:7px}.pip-appearance-styles button{display:flex;align-items:center;gap:10px;width:100%;padding:11px 10px;border:1px solid var(--pip-line);background:transparent;text-align:left;font-size:var(--pip-size-7)}
.pip-appearance-styles button>span{display:grid;place-items:center;width:25px;height:25px;background:color-mix(in srgb,var(--pip-text) 7%,transparent);font-size:var(--pip-size-4)}
.pip-appearance-styles button[aria-pressed=true],.pip-appearance-color button[aria-pressed=true]{border-color:var(--pip-accent);background:color-mix(in srgb,var(--pip-accent) 16%,transparent)}
.pip-appearance-color{display:flex;flex-wrap:wrap;align-items:center;justify-content:space-between;gap:9px;margin-top:13px;padding-top:13px;border-top:1px solid var(--pip-line);font-size:var(--pip-size-4);color:var(--pip-muted)}
.pip-appearance-color>div{display:flex;gap:6px}.pip-appearance-color button{padding:8px 11px;border:1px solid var(--pip-line);background:transparent;color:var(--pip-text)}
/* Scrubbing is a relative turn, painted once per display frame. CSS spin preserves its phase through the gesture. */
.pip-root[data-theme=vinyl][data-tab] .pip-art-frame:focus-within{outline:none}
.pip-vinyl-ring:focus,.pip-vinyl-ring:focus-visible{outline:none}
.pip-root[data-theme=vinyl] .pip-art-frame:has(.pip-vinyl-ring:focus-visible){box-shadow:0 0 0 2px var(--pip-bg),0 0 0 4px var(--pip-accent),0 8px 26px var(--pip-swatch-61)}
.pip-root[data-theme=vinyl] .pip-vinyl-rotor{transform:rotate(var(--pip-scrub-angle,0deg));will-change:transform,rotate}
.pip-root[data-theme=vinyl][data-scrubbing=true] .pip-vinyl-rotor{animation-play-state:paused}
.pip-root[data-scrubbing=true] .pip-vinyl-progress{transition:none}
.pip-root[data-theme=vinyl] .pip-art-frame::before{background:conic-gradient(from -30deg,transparent,color-mix(in srgb,var(--pip-accent) 28%,transparent) 7%,transparent 16%,transparent 45%,var(--pip-swatch-63) 57%,transparent 68%)}
.pip-root[data-theme=vinyl] .pip-art-frame{border-color:color-mix(in srgb,var(--pip-accent) 48%,var(--pip-line))}
.pip-reduce-motion .pip-root[data-theme=vinyl] .pip-vinyl-rotor{transform:none}
@media(prefers-reduced-motion:reduce){.pip-root:not([data-music-motion=full])[data-theme=vinyl] .pip-vinyl-rotor{transform:none}}
@media(max-height:460px){.pip-volume-slider{--pip-volume-travel:63px;height:75px}}
/* Two oversized artwork lights drift independently. Blur stays static on the layers so only transforms animate. */
.pip-root[data-theme] .pip-bg{background-size:0 0;background-repeat:no-repeat;filter:none;opacity:.57;transform:none;isolation:isolate}
.pip-root[data-theme] .pip-bg::before,.pip-root[data-theme] .pip-bg::after{content:'';position:absolute;inset:-18%;background-image:inherit;background-size:cover;background-position:center;pointer-events:none;filter:blur(40px) saturate(1.18);will-change:transform;animation-play-state:paused}
.pip-root[data-theme] .pip-bg::before{opacity:.86;mask-image:radial-gradient(ellipse at 32% 35%,var(--pip-swatch-16) 12%,transparent 76%);-webkit-mask-image:radial-gradient(ellipse at 32% 35%,var(--pip-swatch-16) 12%,transparent 76%);animation:pipArtworkDriftA 16s ease-in-out infinite alternate;animation-play-state:paused}
.pip-root[data-theme] .pip-bg::after{opacity:.75;mix-blend-mode:screen;mask-image:radial-gradient(ellipse at 72% 70%,var(--pip-swatch-16) 8%,transparent 73%);-webkit-mask-image:radial-gradient(ellipse at 72% 70%,var(--pip-swatch-16) 8%,transparent 73%);animation:pipArtworkDriftB 19s ease-in-out infinite alternate;animation-play-state:paused}
.pip-root[data-theme][data-playing=true] .pip-bg::before,.pip-root[data-theme][data-playing=true] .pip-bg::after{animation-play-state:running}
@keyframes pipArtworkDriftA{from{transform:translate3d(-8%,-6%,0) rotate(-7deg) scale(1.12)}to{transform:translate3d(9%,7%,0) rotate(8deg) scale(1.2)}}
@keyframes pipArtworkDriftB{from{transform:translate3d(8%,5%,0) rotate(9deg) scale(1.18)}to{transform:translate3d(-9%,-7%,0) rotate(-8deg) scale(1.1)}}
.pip-reduce-motion .pip-root[data-theme] .pip-bg::before,.pip-reduce-motion .pip-root[data-theme] .pip-bg::after{animation:none;transform:scale(1.12)}
@media(prefers-reduced-motion:reduce){.pip-root:not([data-music-motion=full])[data-theme] .pip-bg::before,.pip-root:not([data-music-motion=full])[data-theme] .pip-bg::after{animation:none;transform:scale(1.12)}}

/* Account motion choices also drive previews when the OS preference is unchanged. */
.pip-root[data-music-motion=reduced][data-theme=vinyl] .pip-vinyl-rotor{animation:none;transform:none}
.pip-root[data-music-motion=reduced][data-theme] .pip-bg::before,.pip-root[data-music-motion=reduced][data-theme] .pip-bg::after{animation:none;transform:scale(1.12)}

/* Le transport reste sur une seule ligne ; les outils ont leur rangée indépendante. */
.pip-root[data-theme]{padding-bottom:var(--pip-pad)}
.pip-root[data-theme][data-tab] .pip-control-row{grid-template-columns:64px minmax(0,1fr) 64px;gap:6px 4px}
.pip-root[data-theme][data-tab] .pip-controls{display:flex;flex-wrap:nowrap;align-items:center;justify-content:center;grid-column:1/-1;grid-row:1;gap:12px;min-width:0}
.pip-root[data-theme][data-tab] .pip-controls .pip-btn{flex:none;position:relative;grid-column:auto;grid-row:auto;display:grid;width:30px;height:30px;aspect-ratio:1;border-radius:50%;transition:color .18s ease,background .18s ease,border-color .18s ease,transform .18s ease}
.pip-root[data-theme][data-tab] .pip-controls .pip-play{width:54px;height:54px}
.pip-root[data-theme][data-tab] .pip-controls :is(.pip-shuffle,.pip-repeat){color:var(--pip-muted)}
.pip-root[data-theme][data-tab] .pip-controls :is(.pip-shuffle,.pip-repeat) svg{width:20px;height:20px;fill:none}
.pip-root[data-theme][data-tab] :is(.pip-shuffle,.pip-repeat,.pip-lyrics-toggle,.pip-bottom-queue)[aria-pressed=true]{color:var(--pip-accent);border-color:color-mix(in srgb,var(--pip-accent) 36%,transparent);background:color-mix(in srgb,var(--pip-accent) 13%,transparent)}
.pip-root[data-theme][data-tab] :is(.pip-shuffle,.pip-repeat):hover{color:var(--pip-text);background:color-mix(in srgb,var(--pip-text) 9%,transparent)}
.pip-root[data-theme][data-tab] :is(.pip-shuffle,.pip-repeat)[aria-pressed=true]:hover{color:var(--pip-accent);background:color-mix(in srgb,var(--pip-accent) 21%,transparent)}
.pip-repeat[data-repeat-mode="2"]::after{content:"1";position:absolute;left:50%;top:50%;transform:translate(-50%,-50%);font-size:calc(var(--pip-size-3) * .9);font-weight:700;line-height:1;color:currentColor;pointer-events:none}
.pip-root[data-theme][data-tab] .pip-volume-row{grid-column:1;grid-row:2;justify-self:start}
.pip-root[data-theme][data-tab] .pip-volume-row>.pip-icon,.pip-root[data-theme][data-tab] .pip-view-controls>.pip-icon{width:30px;height:30px;border-radius:50%}
.pip-root[data-theme][data-tab] .pip-view-controls{grid-column:3;grid-row:2;justify-self:end;display:flex;align-items:center;gap:4px}
.pip-root[data-theme][data-tab] .pip-bottom-queue{grid-column:auto;grid-row:auto}
.pip-root[data-theme][data-tab] .mpa-pip-actions{grid-column:2;grid-row:2;justify-self:center;gap:4px}
.pip-root[data-theme][data-tab] .mpa-pip-actions .mpa-button{width:30px;height:30px;padding:5px;border-color:transparent;background:transparent}
.pip-root[data-theme][data-tab] .mpa-pip-actions .mpa-button svg{width:19px;height:19px}
.pip-root[data-theme] #pip-tab-cover{display:none}
.pip-root[data-theme][data-tab] #pip-tab-lyrics:not([hidden]){display:grid}
@media(min-width:360px) and (min-height:461px){.pip-root[data-theme][data-tab] .pip-controls{gap:14px}.pip-root[data-theme][data-tab] .pip-controls .pip-btn{width:34px;height:34px}.pip-root[data-theme][data-tab] .pip-controls .pip-play{width:58px;height:58px}}
@media(max-height:460px){.pip-root[data-theme][data-tab] .pip-controls{gap:8px}.pip-root[data-theme][data-tab] .pip-controls .pip-play{width:44px;height:44px}}
@media(min-width:500px) and (min-height:650px){.pip-root[data-theme][data-tab] .pip-controls{gap:18px}.pip-root[data-theme][data-tab] .pip-controls .pip-btn{width:36px;height:36px}.pip-root[data-theme][data-tab] .pip-controls .pip-play{width:66px;height:66px}}
/* Une fenêtre basse devient une barre musicale ; les paroles et la file peuvent la déployer. */
@media(max-height:260px){
  .pip-root[data-theme][data-tab]{--pip-pad:10px;display:block;padding:var(--pip-pad)}
  .pip-root[data-theme][data-tab] .pip-header{position:absolute;top:10px;right:10px;gap:4px;height:26px}
  .pip-root[data-theme][data-tab] .pip-header .pip-icon{width:26px;height:26px}
  .pip-root[data-theme][data-tab] .pip-brand{display:none}
  .pip-root[data-theme][data-tab=cover] .pip-stage{display:none}
  .pip-root[data-theme][data-tab] .pip-deck{height:100%;align-content:center;gap:4px}
  .pip-root[data-theme][data-tab] .pip-meta{position:static;display:grid;grid-template-columns:40px minmax(0,1fr);grid-template-rows:auto auto;gap:1px 9px;min-height:40px;padding-right:94px;text-align:left}
  .pip-desktop .pip-root[data-theme][data-tab] .pip-meta{-webkit-app-region:drag}
  .pip-root[data-theme][data-tab] .pip-thumb{display:block;grid-column:1;grid-row:1/3;width:40px;height:40px;object-fit:cover}
  .pip-root[data-theme][data-tab] .pip-title{grid-column:2;grid-row:1;align-self:end;font-size:var(--pip-size-15);-webkit-line-clamp:1}
  .pip-root[data-theme][data-tab] .pip-artist{grid-column:2;grid-row:2;align-self:start;font-size:var(--pip-size-8)}
  .pip-root[data-theme][data-tab] .pip-control-row{gap:2px 4px}
  .pip-root[data-theme][data-tab] .pip-controls{gap:10px}
  .pip-root[data-theme][data-tab] .pip-controls .pip-btn{width:28px;height:28px}
  .pip-root[data-theme][data-tab] .pip-controls .pip-play{width:36px;height:36px}
  .pip-root[data-theme][data-tab] .pip-progress-row{grid-row:auto;gap:8px}
  .pip-root[data-theme][data-tab] .pip-progress-row .pip-seek{height:12px;background-size:100% 3px;background-repeat:no-repeat;background-position:center}
}

@media(max-height:260px){
}


`;
  window.CvMusicPiPThemes = Object.freeze({ list, normalize, html, css: () => THEMES_CSS, apply, previewDocument });
})();
