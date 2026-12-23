'use strict';
/* CinéVault · vitrine publique (accueil, guide, applications). Aucun module, aucune librairie.
   Données « à l'affiche » : /api/public/cinema (?lang=en en anglais; TMDB seulement, jamais le catalogue du foyer),
   avec une sélection locale de secours pour une visite hors ligne.
   Textes : i18n.js (chargé avant) traduit la page; t() traduit les textes créés ici. */
(() => {
  const root = document.documentElement;
  const i18n = window.cvI18n || { lang: 'fr', locale: 'fr-CA', t: (text, ...args) => args.reduce((out, value, n) => out.replace('{' + n + '}', value), text), soft: text => text };
  const { t, soft } = i18n;
  const reduce = matchMedia('(prefers-reduced-motion: reduce)');
  const $ = (selector, scope = document) => scope.querySelector(selector);
  const $$ = (selector, scope = document) => [...scope.querySelectorAll(selector)];
  const svg = name => {
    const el = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
    el.setAttribute('class', 'i');
    el.setAttribute('aria-hidden', 'true');
    const use = document.createElementNS('http://www.w3.org/2000/svg', 'use');
    use.setAttribute('href', '#i-' + name);
    el.append(use);
    return el;
  };

  /* ── En-tête, menu, retour en haut, lien actif ───────────────────────── */
  const top = $('[data-top]');
  const menu = $('[data-menu]');
  const nav = $('#nav');
  const toTop = $('[data-to-top]');
  const navLinks = $$('.nav > a[href^="#"]').map(link => ({ link, section: document.getElementById(link.hash.slice(1)) })).filter(x => x.section);
  function setMenu(open) {
    top.classList.toggle('is-open', open);
    menu.setAttribute('aria-expanded', String(open));
    menu.setAttribute('aria-label', open ? t('Fermer le menu') : t('Ouvrir le menu'));
    menu.querySelector('use').setAttribute('href', open ? '#i-close' : '#i-menu');
  }
  menu.addEventListener('click', () => setMenu(menu.getAttribute('aria-expanded') !== 'true'));
  nav.addEventListener('click', event => { if (event.target.closest('a')) setMenu(false); });
  document.addEventListener('keydown', event => {
    if (event.key === 'Escape' && menu.getAttribute('aria-expanded') === 'true') { setMenu(false); menu.focus(); }
  });
  document.addEventListener('click', event => {
    if (menu.getAttribute('aria-expanded') === 'true' && !top.contains(event.target)) setMenu(false);
  });
  matchMedia('(min-width: 1121px)').addEventListener('change', event => { if (event.matches) setMenu(false); });

  const heroScenes = $('.hero-scenes');
  let ticking = false, current = null;
  function onScroll() {
    ticking = false;
    const y = scrollY;
    top.classList.toggle('is-scrolled', y > 30);
    toTop.classList.toggle('is-shown', y > innerHeight * 1.2);
    if (heroScenes && !reduce.matches && y < innerHeight * 1.2) heroScenes.style.transform = `translate3d(0, ${(y * 0.22).toFixed(1)}px, 0)`;
    const mark = 140;
    const active = navLinks.findLast(({ section }) => section.getBoundingClientRect().top <= mark && section.getBoundingClientRect().bottom > mark);
    const next = active?.link || null;
    if (next !== current) {
      current?.removeAttribute('aria-current');
      next?.setAttribute('aria-current', 'location');
      current = next;
    }
  }
  addEventListener('scroll', () => { if (!ticking) { ticking = true; requestAnimationFrame(onScroll); } }, { passive: true });
  addEventListener('resize', onScroll, { passive: true });
  onScroll();

  /* ── Apparitions au défilement ───────────────────────────────────────── */
  const reveals = $$('[data-reveal]');
  if (reduce.matches || !('IntersectionObserver' in window)) {
    root.classList.add('no-reveal');
  } else {
    const order = new Map();
    for (const el of reveals) {
      const n = order.get(el.parentElement) || 0;
      order.set(el.parentElement, n + 1);
      if (n) el.style.setProperty('--delay', Math.min(n, 5) * 90 + 'ms');
    }
    const settle = el => {
      // Une fois visible, l'élément retrouve ses propres transitions (survol, etc.).
      el.removeAttribute('data-reveal');
      el.style.removeProperty('--delay');
    };
    const observer = new IntersectionObserver(entries => {
      for (const entry of entries) {
        if (!entry.isIntersecting) continue;
        const el = entry.target;
        el.classList.add('is-in');
        observer.unobserve(el);
        setTimeout(() => settle(el), 1500 + (parseFloat(el.style.getPropertyValue('--delay')) || 0));
      }
    }, { rootMargin: '0px 0px -6% 0px', threshold: 0.06 });
    reveals.forEach(el => observer.observe(el));
  }

  /* ── Halo doré qui suit le pointeur sur les cartes ───────────────────── */
  if (matchMedia('(hover: hover)').matches) {
    for (const card of $$('.tile')) {
      card.addEventListener('pointermove', event => {
        const r = card.getBoundingClientRect();
        card.style.setProperty('--mx', (event.clientX - r.left) + 'px');
        card.style.setProperty('--my', (event.clientY - r.top) + 'px');
      });
    }
  }

  if ($('[data-hero]')) home();
  if ($('.toc')) guide();
  if ($('#entry-dialog')) downloads();

  function home() {
  /* ── Données « à l'affiche » ─────────────────────────────────────────── */
  const films = [
    [157336, 'Interstellar', 2014, 'Science-fiction', '2 h 49', 'Christopher Nolan', 'Alors que les récoltes disparaissent sur Terre, Cooper quitte ses enfants pour chercher une planète habitable de l’autre côté d’un trou de ver.'],
    [569094, 'Spider-Man : Across the Spider-Verse', 2023, 'Animation', '2 h 20', 'Joaquim Dos Santos, Kemp Powers et Justin K. Thompson', 'Miles retrouve Gwen et découvre une société de Spider-Héros. Pour sauver un proche, il va devoir remettre en cause les règles du multivers.'],
    [872585, 'Oppenheimer', 2023, 'Drame historique', '3 h 01', 'Christopher Nolan', 'Pendant la Seconde Guerre mondiale, le physicien Robert Oppenheimer dirige le laboratoire de Los Alamos. Des années plus tard, ses choix sont passés au crible.'],
    [1184918, 'Le Robot sauvage', 2024, 'Animation', '1 h 42', 'Chris Sanders', 'Sur une île inhabitée, Roz, un robot domestique, apprend le langage des animaux et se retrouve chargée d’élever un oison.'],
    [361743, 'Top Gun : Maverick', 2022, 'Action', '2 h 10', 'Joseph Kosinski', 'Maverick revient à Top Gun pour entraîner une équipe de pilotes. Parmi eux, le fils de son ancien coéquipier le confronte à son passé.'],
    [335984, 'Blade Runner 2049', 2017, 'Science-fiction', '2 h 44', 'Denis Villeneuve', 'À Los Angeles, une découverte sous un arbre mort pousse l’agent K à retrouver Rick Deckard, disparu depuis trente ans.'],
    [120467, 'The Grand Budapest Hotel', 2014, 'Comédie', '1 h 40', 'Wes Anderson', 'Un concierge et son jeune protégé se retrouvent au cœur d’une querelle d’héritage autour d’un tableau de la Renaissance.'],
    [693134, 'Dune : Deuxième partie', 2024, 'Science-fiction', '2 h 45', 'Denis Villeneuve', 'Sur Arrakis, Paul rejoint Chani et les Fremen. À mesure que la révolte s’étend, il entrevoit le prix que pourrait coûter sa vengeance.'],
    [1061474, 'Superman', 2025, 'Aventure', '2 h 10', 'James Gunn', 'Mis en cause après une intervention à l’étranger, Superman doit regagner la confiance du public alors que Lex Luthor prépare sa riposte.'],
    [1022789, 'Vice-versa 2', 2024, 'Animation', '1 h 37', 'Kelsey Mann', 'Riley entre dans l’adolescence. Au quartier général de ses émotions, l’arrivée d’Anxiété bouleverse les plans de Joie.'],
    [603, 'Matrix', 1999, 'Science-fiction', '2 h 15', 'Lana et Lilly Wachowski', 'Une mystérieuse invitation conduit Neo, programmeur le jour et pirate la nuit, à remettre en question la réalité qui l’entoure.'],
    [27205, 'Inception', 2010, 'Suspense', '2 h 28', 'Christopher Nolan', 'Cobb sait dérober des secrets dans les rêves. Pour rentrer chez lui, il doit cette fois implanter une idée dans l’esprit d’un héritier.'],
  ];
  const series = [
    [100088, 'The Last of Us', 2023, 'Drame', '', 'Craig Mazin et Neil Druckmann', 'Joel accepte d’escorter Ellie hors d’une zone de quarantaine. Leur traversée des États-Unis bouleverse ce que chacun croyait pouvoir attendre de l’autre.'],
    [94605, 'Arcane', 2021, 'Animation', '', 'Christian Linke et Alex Yee', 'Deux sœurs grandissent dans les bas-fonds de Zaun. Une invention qui rapproche magie et technologie précipite leur ville dans un conflit avec Piltover.'],
    [66732, 'Stranger Things', 2016, 'Fantastique', '', 'Matt et Ross Duffer', 'À Hawkins, quatre amis passent leurs soirées à jouer à Donjons et Dragons. Quand l’un d’eux disparaît, les autres croisent une enfant aux pouvoirs étranges.'],
    [106379, 'Fallout', 2024, 'Science-fiction', '', 'Geneva Robertson-Dworet et Graham Wagner', 'Lucy quitte la sécurité de son abri souterrain et découvre ce qu’est devenue la Californie deux siècles après une guerre nucléaire.'],
    [119051, 'Mercredi', 2022, 'Fantastique', '', 'Alfred Gough et Miles Millar', 'À l’académie Nevermore, Mercredi Addams tente de comprendre ses visions tout en enquêtant sur une série de crimes.'],
    [84958, 'Loki', 2021, 'Aventure', '', 'Michael Waldron', 'Arrêté par une organisation qui surveille le cours du temps, Loki se voit confier une enquête dont le suspect lui ressemble étrangement.'],
    [93405, 'Squid Game', 2021, 'Suspense', '', 'Hwang Dong-hyeok', 'Des centaines de personnes criblées de dettes acceptent de participer à des jeux d’enfants. Le premier tour en révèle les véritables enjeux.'],
    [70523, 'Dark', 2017, 'Mystère', '', 'Baran bo Odar et Jantje Friese', 'À Winden, deux disparitions réveillent les secrets de quatre familles dont les histoires se croisent à plusieurs décennies d’intervalle.'],
    [92749, 'Moon Knight', 2022, 'Fantastique', '', 'Jeremy Slater', 'Un employé de musée sujet à des pertes de mémoire découvre qu’il partage sa vie avec un mercenaire lié à une divinité égyptienne.'],
    [76479, 'The Boys', 2019, 'Satire', '', 'Eric Kripke', 'Après un drame personnel, Hughie rejoint une équipe déterminée à dévoiler les abus des superhéros les plus célèbres du monde.'],
  ];
  // Le navigateur ne contacte YouTube que si le visiteur ouvre une bande-annonce.
  const trailers = {
    693134: 'e-_NMJ1JIbk', 157336: 'HsPP6xSzQoE', 569094: 'hrCX4trbaNE', 1184918: 'd-Hcb8hJ1xg',
    335984: 'gCcx85zbxz4', 872585: 'gOMntAPrcAU', 361743: 'MNXRV-OspoY', 1022789: 'Jlme9-wFQxk',
    120467: 'Lo1nz-scO4Q', 603: 'D4eJx-0g3Do', 1061474: 'qu5n7RALVpE', 27205: 'HcoZbHBDHQA',
    100088: 'uLtkt8BonwM', 94605: 'OweSahDkNtI', 66732: 'l7nzodXfVsg', 106379: 'AWRp_pfdkNg',
    119051: 'X7UoGHx7MDI', 84958: 'iYpS70gCsvw', 93405: 'GYoD8oOH31M', 70523: 'M4GIS5WoIIw',
    92749: 'x7Krla_UxRg', 76479: 'M1bhOaLV4FU',
  };
  const logos = new Set([100088, 1184918, 157336, 569094, 66732, 693134, 94605]);
  const fallback = [films, series].map((group, index) => group.map(([id, title, year, genre, duration, author, story]) => ({
    id, title, year, genre, duration, author, story, kind: index ? 'tv' : 'movie',
    videos: trailers[id] ? [trailers[id]] : [],
    poster: `cinema/${id}.jpg`, scene: `cinema/${id}-scene.jpg`, logo: logos.has(id) ? `cinema/${id}.png` : '',
  })));
  const originals = [693134, 100088, 569094, 157336, 94605, 1184918, 66732].map(id => fallback.flat().find(item => item.id === id));
  const imageURL = (path, size) => /^\/[a-zA-Z0-9_-]+\.(jpg|png|webp)$/.test(path || '') ? `/api/image?size=${size}&path=${encodeURIComponent(path)}` : '';
  const nbsp = text => String(text || '').replaceAll(' h ', ' h ');
  // « 2 h 45 » devient « 2h 45m » en anglais.
  const duration = text => i18n.lang === 'en' ? String(text || '').replace(/^(\d+) h (\d+)$/, '$1h $2m').replace(/^(\d+) h$/, '$1h') : nbsp(text);
  const genre = text => soft(text || '');
  const metadata = item => [item.year, genre(item.genre), item.kind === 'tv' ? t('Série') : duration(item.duration) || t('Film')].filter(Boolean).join(' · ');

  /* ── Fiche et bande-annonce ──────────────────────────────────────────── */
  const sheet = $('[data-sheet]');
  const sheetImg = $('.sheet-media > img', sheet);
  const stage = $('.sheet-trailer', sheet);
  const trailerBtn = $('[data-sheet-trailer]', sheet);
  let sheetItem = null;
  function stopTrailer() {
    stage.replaceChildren();
    stage.hidden = true;
    sheet.classList.remove('is-playing');
    trailerBtn.setAttribute('aria-expanded', 'false');
    trailerBtn.querySelector('span').textContent = t('Bande-annonce');
    trailerBtn.querySelector('use').setAttribute('href', '#i-play');
  }
  function playTrailer() {
    if (!stage.hidden) { stopTrailer(); return; }
    const key = sheetItem?.videos?.[0];
    if (!key) return;
    const frame = document.createElement('iframe');
    frame.title = t('Bande-annonce') + ' · ' + sheetItem.title;
    frame.allow = 'autoplay; encrypted-media; fullscreen; picture-in-picture';
    frame.referrerPolicy = 'strict-origin-when-cross-origin';
    frame.src = `https://www.youtube-nocookie.com/embed/${key}?` + new URLSearchParams({ autoplay: 1, playsinline: 1, rel: 0, hl: i18n.lang });
    stage.replaceChildren(frame);
    stage.hidden = false;
    sheet.classList.add('is-playing');
    sheet.scrollTop = 0;
    trailerBtn.setAttribute('aria-expanded', 'true');
    trailerBtn.querySelector('span').textContent = t('Fermer la bande-annonce');
    trailerBtn.querySelector('use').setAttribute('href', '#i-close');
  }
  function showTitle(item, watch = false) {
    if (!item) return;
    stopTrailer();
    sheetItem = item;
    sheetImg.onerror = () => { sheetImg.onerror = null; sheetImg.src = item.poster; };
    sheetImg.src = item.scene || item.poster;
    $('.sheet-meta', sheet).textContent = metadata(item);
    $('#sheet-title').textContent = item.title;
    $('.sheet-story', sheet).textContent = item.story || t('Le résumé en français n’est pas encore disponible.');
    $('.sheet-credit', sheet).textContent = item.author ? t(item.kind === 'tv' ? 'Création · {0}' : 'Réalisation · {0}', item.author) : '';
    $('[data-sheet-find]', sheet).href = '/#/recherche/' + encodeURIComponent(item.title);
    trailerBtn.hidden = !item.videos?.length;
    $('.sheet-note', sheet).hidden = !item.videos?.length;
    sheet.showModal();
    sheet.scrollTop = 0;
    if (watch) playTrailer();
  }
  trailerBtn.addEventListener('click', playTrailer);
  $('.sheet-close', sheet).addEventListener('click', () => sheet.close());
  sheet.addEventListener('close', stopTrailer);
  sheet.addEventListener('click', event => {
    if (event.target !== sheet) return;
    const r = sheet.getBoundingClientRect();
    if (event.clientX < r.left || event.clientX > r.right || event.clientY < r.top || event.clientY > r.bottom) sheet.close();
  });

  /* ── Héros : œuvres à l'affiche ──────────────────────────────────────── */
  const hero = $('[data-hero]');
  const now = $('.now', hero);
  const nowTitle = $('.now-title', now);
  const nowMeta = $('.now-meta', now);
  const nowTrailer = $('[data-now-trailer]', now);
  const dotsBox = $('.now-dots', now);
  const pauseBtn = $('.now-pause', now);
  const DURATION = 8000;
  let spotlight = [originals[0]], index = 0, dots = [], progress = null, request = 0;
  let paused = reduce.matches, heroVisible = true;

  function syncPlayback() {
    const hold = paused || document.hidden || !heroVisible || sheet.open || now.matches(':hover, :focus-within');
    if (progress && progress.playState !== 'finished') hold ? progress.pause() : progress.play();
    pauseBtn.setAttribute('aria-label', paused ? t('Reprendre le défilement') : t('Suspendre le défilement'));
    pauseBtn.title = pauseBtn.getAttribute('aria-label');
    pauseBtn.querySelector('use').setAttribute('href', paused ? '#i-play' : '#i-pause');
  }
  function markActive() {
    dots.forEach((dot, i) => dot.setAttribute('aria-current', String(i === index)));
    progress?.cancel();
    progress = null;
    const fill = dots[index]?.querySelector('.fill');
    if (!fill || spotlight.length < 2) return;
    progress = fill.animate([{ transform: 'scaleX(0)' }, { transform: 'scaleX(1)' }], { duration: DURATION, fill: 'both' });
    progress.onfinish = () => show((index + 1) % spotlight.length);
    syncPlayback();
  }
  function paint(item, img, logo) {
    const previous = [...heroScenes.children];
    img.alt = '';
    img.className = '';
    heroScenes.append(img);
    requestAnimationFrame(() => requestAnimationFrame(() => img.classList.add('is-on')));
    setTimeout(() => previous.forEach(el => el.remove()), 1500);
    let mark;
    if (logo?.naturalWidth) {
      mark = logo;
      mark.className = 'now-logo';
      mark.alt = '';
    } else {
      mark = document.createElement('strong');
      mark.textContent = item.title;
    }
    nowTitle.firstElementChild.replaceWith(mark);
    nowMeta.textContent = metadata(item);
    nowTitle.setAttribute('aria-label', t('Voir la fiche de {0}', item.title));
    nowTrailer.hidden = !item.videos?.length;
    if (!reduce.matches) nowTitle.animate([{ opacity: 0, transform: 'translateY(10px)' }, { opacity: 1, transform: 'none' }], { duration: 600, easing: 'cubic-bezier(.2,.7,.2,1)' });
  }
  async function show(i, list = spotlight, attempts = 0) {
    const seq = ++request;
    const item = list[i];
    if (list === spotlight && i === index && heroScenes.firstElementChild) { markActive(); return; }
    const img = new Image(), logo = new Image();
    img.decoding = 'async';
    img.src = item.scene;
    if (item.logo) logo.src = item.logo;
    const [scene] = await Promise.allSettled([img.decode(), item.logo ? logo.decode() : null]);
    if (seq !== request) return;
    if (scene.status === 'rejected') {
      if (attempts + 1 < list.length) return show((i + 1) % list.length, list, attempts + 1);
      if (list !== originals) setList(originals);
      return;
    }
    if (list !== spotlight) {
      spotlight = list;
      dots = list.map((entry, n) => {
        const dot = document.createElement('button');
        dot.type = 'button';
        dot.setAttribute('aria-label', entry.title);
        dot.append(Object.assign(document.createElement('span'), { className: 'fill' }));
        dot.addEventListener('click', () => show(n));
        return dot;
      });
      dotsBox.replaceChildren(...dots);
      pauseBtn.hidden = dotsBox.hidden = list.length < 2;
    }
    index = i;
    paint(item, img, logo);
    markActive();
  }
  function setList(list) {
    if (!list.length) return;
    // La première œuvre déjà affichée reste en place : pas de fondu inutile.
    if (spotlight.length === 1 && list[0].scene === spotlight[0].scene) { spotlight = []; index = -1; }
    show(0, list);
  }
  $$('[data-now-open]', now).forEach(button => button.addEventListener('click', () => showTitle(spotlight[index] || originals[0])));
  nowTrailer.addEventListener('click', () => showTitle(spotlight[index] || originals[0], true));
  pauseBtn.addEventListener('click', () => { paused = !paused; syncPlayback(); });
  dotsBox.addEventListener('keydown', event => {
    if (!['ArrowLeft', 'ArrowRight'].includes(event.key)) return;
    event.preventDefault();
    const next = (dots.indexOf(event.target) + (event.key === 'ArrowRight' ? 1 : -1) + dots.length) % dots.length;
    dots[next].focus();
    show(next);
  });
  for (const type of ['pointerenter', 'pointerleave', 'focusin', 'focusout']) now.addEventListener(type, () => requestAnimationFrame(syncPlayback));
  document.addEventListener('visibilitychange', syncPlayback);
  sheet.addEventListener('close', syncPlayback);
  new MutationObserver(syncPlayback).observe(sheet, { attributes: true, attributeFilter: ['open'] });
  new IntersectionObserver(([entry]) => { heroVisible = entry.isIntersecting; syncPlayback(); }).observe(hero);
  reduce.addEventListener('change', () => { paused = reduce.matches; syncPlayback(); });
  let touch = null;
  hero.addEventListener('touchstart', event => { touch = event.touches.length === 1 ? event.touches[0] : null; }, { passive: true });
  hero.addEventListener('touchend', event => {
    if (!touch || spotlight.length < 2) return;
    const dx = event.changedTouches[0].clientX - touch.clientX, dy = event.changedTouches[0].clientY - touch.clientY;
    touch = null;
    if (Math.abs(dx) > Math.max(60, 2 * Math.abs(dy))) show((index + (dx < 0 ? 1 : -1) + spotlight.length) % spotlight.length);
  }, { passive: true });

  /* ── Rayon d'affiches ────────────────────────────────────────────────── */
  const rail = $('[data-rail]');
  const tabs = $$('.switch button');
  const prev = $('[data-shelf-prev]'), next = $('[data-shelf-next]');
  let groups = null, tab = 0;
  function arrows() {
    prev.disabled = rail.scrollLeft < 4;
    next.disabled = rail.scrollWidth - rail.clientWidth - rail.scrollLeft < 4;
  }
  function renderShelf(i) {
    if (!groups) return;
    tab = i;
    tabs.forEach((button, n) => button.setAttribute('aria-pressed', String(n === i)));
    rail.setAttribute('aria-label', tabs[i].textContent);
    rail.replaceChildren(...groups[i].map((item, n) => {
      const card = document.createElement('button');
      card.type = 'button';
      card.className = 'poster';
      card.style.setProperty('--d', Math.min(n, 8) * 45 + 'ms');
      card.setAttribute('aria-label', t('{0}, {1} : voir la fiche', item.title, metadata(item)));
      const art = document.createElement('span');
      art.className = 'poster-art';
      const img = new Image(342, 513);
      img.alt = '';
      img.loading = 'lazy';
      img.decoding = 'async';
      img.src = item.poster;
      img.onerror = () => { img.onerror = null; img.src = item.scene; img.style.objectPosition = '50% 50%'; };
      const rank = document.createElement('span');
      rank.className = 'poster-rank';
      rank.textContent = n + 1;
      const cta = document.createElement('span');
      cta.className = 'poster-cta';
      cta.append(svg(item.videos?.length ? 'play' : 'info'), item.videos?.length ? t('Fiche et bande-annonce') : t('Voir la fiche'));
      art.append(img, rank, cta);
      const title = document.createElement('strong');
      title.textContent = item.title;
      const meta = document.createElement('small');
      meta.textContent = [item.year, genre(item.genre)].filter(Boolean).join(' · ');
      card.append(art, title, meta);
      card.addEventListener('click', () => showTitle(item));
      return card;
    }));
    if (!reduce.matches) {
      rail.classList.remove('is-swapping');
      void rail.offsetWidth;
      rail.classList.add('is-swapping');
    }
    rail.scrollLeft = 0;
    arrows();
  }
  tabs.forEach((button, i) => button.addEventListener('click', () => renderShelf(i)));
  function slide(direction) {
    const cards = rail.children;
    if (cards.length < 2) return;
    const step = cards[1].offsetLeft - cards[0].offsetLeft;
    rail.scrollBy({ left: direction * step * Math.max(1, Math.floor(rail.clientWidth / step) - 1), behavior: reduce.matches ? 'auto' : 'smooth' });
  }
  prev.addEventListener('click', () => slide(-1));
  next.addEventListener('click', () => slide(1));
  rail.addEventListener('scroll', arrows, { passive: true });
  new ResizeObserver(arrows).observe(rail);
  rail.addEventListener('keydown', event => {
    if (event.key !== 'ArrowRight' && event.key !== 'ArrowLeft') return;
    const card = event.target.closest('.poster');
    const target = event.key === 'ArrowRight' ? card?.nextElementSibling : card?.previousElementSibling;
    if (target) { event.preventDefault(); target.focus(); target.scrollIntoView({ block: 'nearest', inline: 'nearest', behavior: reduce.matches ? 'auto' : 'smooth' }); }
  });

  /* ── Chargement des tendances ────────────────────────────────────────── */
  const stamp = $('[data-shelf-stamp]');
  let loaded = false;
  const useFallback = () => {
    if (loaded) return;
    loaded = true;
    setList(originals);
    groups = fallback;
    renderShelf(tab);
    stamp.textContent = t('Sélection CinéVault');
  };
  const slow = setTimeout(useFallback, 2500);
  async function load(retry = true) {
    try {
      const response = await fetch('/api/public/cinema' + (i18n.lang === 'en' ? '?lang=en' : ''), { credentials: 'omit', signal: AbortSignal.timeout(10000) });
      if (!response.ok) throw new Error(response.status);
      const data = await response.json();
      if (data.refreshing && retry) setTimeout(() => load(false), 15000);
      const fresh = [data.movie, data.tv].map(list => (list || []).map(item => ({
        ...item,
        scene: imageURL(item.scene, 'w1280'), logo: imageURL(item.logo, 'w500'), poster: imageURL(item.poster, 'w342'),
        videos: (item.videos || []).filter(key => /^[\w-]{11}$/.test(key)),
      })).filter(item => item.title && item.scene && item.poster));
      if (fresh.some(list => !list.length)) throw new Error('vide');
      if (sheet.open || document.activeElement?.closest('.rail, .now-dots')) return;
      clearTimeout(slow);
      loaded = true;
      const mixed = fresh[0].flatMap((item, i) => [item, fresh[1][i]]).filter(Boolean);
      const featured = mixed.filter(item => item.logo && item.videos.length);
      setList((featured.length >= 3 ? featured : mixed).slice(0, 7));
      groups = fresh;
      renderShelf(tab);
      const when = new Date((data.updated || Date.now() / 1000) * 1000);
      stamp.textContent = t(data.stale ? 'Tendances TMDB' : 'Tendances du jour') + ' · ' +
        when.toLocaleDateString(i18n.locale, { day: 'numeric', month: 'long' });
    } catch {
      useFallback();
    }
  }
  load();

  /* ── Aperçu de Régie ─────────────────────────────────────────────────── */
  const consoleButtons = $$('.console-nav button');
  const panel = $('.console-panel');
  const rows = $$('.c-row', panel);
  const sections = [
    rows.map(row => [row.querySelector('use').getAttribute('href').slice(3), row.querySelector('strong').textContent, row.querySelector('small').textContent]),
    [['folder', t('Dossiers'), t('Associer un dossier à une bibliothèque')], ['list', t('Organisation'), t('Nommer ou masquer une section')], ['film', t('Catalogue'), t('Actualiser les fiches et les affiches')]],
    [['account', t('Profils'), t('Créer un compte pour chaque personne')], ['users', t('Invitations'), t('Inviter un membre à rejoindre le foyer')], ['lock', t('Autorisations'), t('Choisir les bibliothèques accessibles')]],
    [['activity', t('Historique'), t('Repérer les pics de charge sur 24 h')], ['monitor', t('Carte graphique'), t('Suivre la charge et la mémoire vidéo')], ['server', t('Disques'), t('Vérifier l’espace libre et la santé des volumes')]],
  ];
  consoleButtons.forEach((button, i) => button.addEventListener('click', () => {
    consoleButtons.forEach(other => other.setAttribute('aria-pressed', String(other === button)));
    $('.console-title', panel).textContent = button.textContent.trim();
    sections[i].forEach(([icon, title, text], n) => {
      rows[n].querySelector('use').setAttribute('href', '#i-' + icon);
      rows[n].querySelector('strong').textContent = title;
      rows[n].querySelector('small').textContent = text;
    });
    if (!reduce.matches) rows.forEach((row, n) => row.animate([{ opacity: 0, transform: 'translateX(8px)' }, { opacity: 1, transform: 'none' }], { duration: 380, delay: n * 60, easing: 'cubic-bezier(.2,.7,.2,1)', fill: 'backwards' }));
  }));

  /* ── Paroles du téléphone (aperçu) ───────────────────────────────────── */
  const lyrics = $('[data-lyrics]');
  if (lyrics && !reduce.matches && 'IntersectionObserver' in window) {
    const lines = [...lyrics.children];
    let line = 1, timer = 0;
    const step = () => {
      line = (line + 1) % lines.length;
      lines.forEach((el, n) => { el.classList.toggle('is-on', n === line); el.classList.toggle('is-past', n < line); });
    };
    new IntersectionObserver(([entry]) => {
      clearInterval(timer);
      if (entry.isIntersecting) timer = setInterval(step, 2600);
    }).observe(lyrics);
  }
  }

  /* ── Guide : sommaire actif et copie des commandes ───────────────────── */
  function guide() {
    const links = $$('.toc nav a[href^="#"]');
    const parts = links.map(link => document.getElementById(link.hash.slice(1))).filter(Boolean);
    let active = null;
    const spy = () => {
      const limit = innerHeight * 0.35;
      const part = parts.filter(section => section.getBoundingClientRect().top < limit).pop() || parts[0];
      const link = links.find(a => a.hash === '#' + part?.id) || null;
      if (link === active) return;
      active?.removeAttribute('aria-current');
      link?.setAttribute('aria-current', 'location');
      active = link;
      // Sur téléphone, le sommaire défile à l'horizontale : le lien actif reste visible.
      const bar = link?.parentElement;
      if (bar && bar.scrollWidth > bar.clientWidth) bar.scrollTo({ left: link.offsetLeft - 16, behavior: reduce.matches ? 'auto' : 'smooth' });
    };
    let queued = false;
    addEventListener('scroll', () => {
      if (queued) return;
      queued = true;
      requestAnimationFrame(() => { queued = false; spy(); });
    }, { passive: true });
    spy();

    if (!navigator.clipboard?.writeText) return;
    for (const button of $$('[data-copy-code]')) {
      const code = document.getElementById(button.dataset.copyCode);
      if (!code) continue;
      const label = button.querySelector('span');
      const idle = label.textContent;
      const status = Object.assign(document.createElement('span'), { className: 'copy-status' });
      status.setAttribute('role', 'status');
      button.after(status);
      button.hidden = false;
      let reset = 0;
      button.addEventListener('click', async () => {
        clearTimeout(reset);
        try {
          await navigator.clipboard.writeText(code.textContent.trim());
          status.textContent = t('Commandes copiées.');
          label.textContent = t('Copié');
          button.querySelector('use').setAttribute('href', '#i-check');
        } catch {
          status.textContent = t('Sélectionne les commandes pour les copier manuellement.');
        }
        reset = setTimeout(() => {
          label.textContent = idle;
          status.textContent = '';
          button.querySelector('use').setAttribute('href', '#i-copy');
        }, 2800);
      });
    }
  }

  /* ── Applications : fenêtre de téléchargement ────────────────────────── */
  // Vrais liens : telechargements.json (url, version, taille, sha256), relu à chaque visite.
  // Tant que l'url d'un fichier est vide, la fenêtre annonce qu'il arrive bientôt.
  function downloads() {
    const dialog = $('#entry-dialog');
    if (typeof dialog.showModal !== 'function') return;
    const files = {
      windows: [t('Le lecteur Windows'), t('L’installateur ou la version portable du lecteur Windows.'), 'guide.html#appareils'],
      android: [t('Le lecteur Android'), t('Le fichier APK pour les téléphones et tablettes Android.'), 'guide.html#appareils'],
      tv: [t('Le lecteur Android TV'), t('Le fichier APK pour un appareil Android TV.'), 'guide.html#appareils'],
      regie: [t('CinéVault Serveur · Régie'), t('L’installateur de CinéVault Serveur pour le PC Windows qui héberge tes médias : Régie, serveur, Python et FFmpeg inclus.'), 'guide.html#installation'],
    };
    const links = fetch('telechargements.json', { cache: 'no-cache' })
      .then(response => (response.ok ? response.json() : {}))
      .catch(() => ({}));
    // Seulement une adresse https ou un chemin de ce site : jamais javascript:, data:…
    const safeUrl = value => {
      const url = typeof value === 'string' ? value.trim() : '';
      return /^(?:https:\/\/[^\s"'<>]+|\/(?!\/)[^\s"'<>]*)$/.test(url) ? url : '';
    };
    const text = value => (typeof value === 'string' ? value.trim() : '');
    const get = $('#entry-download');
    const next = $('#entry-next');
    const meta = $('#entry-meta');
    const sum = $('#entry-sha');
    for (const button of $$('[data-entry="download"]')) {
      button.addEventListener('click', async () => {
        const platform = button.dataset.platform;
        const file = files[platform];
        const data = await links;
        const link = (data && typeof data === 'object' && data[platform]) || {};
        const url = file ? safeUrl(link.url) : '';
        $('#entry-title').textContent = file ? file[0] : t('Télécharger CinéVault');
        $('#entry-description').textContent = !file
          ? t('Les fichiers à télécharger seront proposés ici. Retrouve les formats et les étapes de configuration sur la page Applications.')
          : url ? file[1] : file[1] + ' ' + t('Bientôt disponible : le lien de téléchargement sera ajouté ici.');
        get.hidden = !url;
        if (url) get.href = url;
        else get.removeAttribute('href');
        const facts = url ? [text(link.version) && t('Version {0}', text(link.version)), text(link.taille)].filter(Boolean) : [];
        meta.textContent = facts.join(' · ');
        meta.hidden = !facts.length;
        const hash = url ? text(link.sha256).toLowerCase() : '';
        sum.hidden = !/^[0-9a-f]{64}$/.test(hash);
        sum.querySelector('code').textContent = sum.hidden ? '' : hash;
        next.className = url ? 'btn btn-glass' : 'btn btn-gold';
        next.href = file ? file[2] : 'applications.html#lecteurs';
        next.textContent = file ? t('Voir les étapes d’installation') : t('Comparer les applications');
        dialog.showModal();
      });
    }
    dialog.addEventListener('click', event => {
      if (event.target !== dialog) return;
      const r = dialog.getBoundingClientRect();
      if (event.clientX < r.left || event.clientX > r.right || event.clientY < r.top || event.clientY > r.bottom) dialog.close();
    });
  }
})();
