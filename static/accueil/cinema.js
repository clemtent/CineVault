'use strict';

// Sélection de secours en cas de première visite hors ligne.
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
// Le navigateur contacte YouTube uniquement si le visiteur ouvre une bande-annonce.
const trailers = {
  693134:'e-_NMJ1JIbk', 157336:'HsPP6xSzQoE', 569094:'hrCX4trbaNE', 1184918:'d-Hcb8hJ1xg',
  335984:'gCcx85zbxz4', 872585:'gOMntAPrcAU', 361743:'MNXRV-OspoY', 1022789:'Jlme9-wFQxk',
  120467:'Lo1nz-scO4Q', 603:'D4eJx-0g3Do', 1061474:'qu5n7RALVpE', 27205:'HcoZbHBDHQA',
  100088:'uLtkt8BonwM', 94605:'OweSahDkNtI', 66732:'l7nzodXfVsg', 106379:'AWRp_pfdkNg',
  119051:'X7UoGHx7MDI', 84958:'iYpS70gCsvw', 93405:'GYoD8oOH31M', 70523:'M4GIS5WoIIw',
  92749:'x7Krla_UxRg', 76479:'M1bhOaLV4FU',
};
const fallback = [films, series].map((group,index) => group.map(([id,title,year,genre,duration,author,story]) =>
  ({id,title,year,genre,duration,author,story,kind:index ? 'tv' : 'movie',videos:[trailers[id]],
    poster:'cinema/'+id+'.jpg', scene:'cinema/'+id+'-scene.jpg', logo:'cinema/'+id+'.png'})));
const originals = [693134,100088,569094,157336,94605,1184918,66732].map(id => fallback.flat().find(item => item.id === id));
const motion = matchMedia('(prefers-reduced-motion: reduce)');
const sheet = document.querySelector('.movie-sheet');
const metadata = item => [item.year,item.genre,item.kind === 'tv' ? 'Série' : item.duration?.replaceAll(' ','\u00a0') || 'Film'].filter(Boolean).join(' · ');
const imageURL = (path, size) => /^\/[a-zA-Z0-9_-]+\.(jpg|png|webp)$/.test(path)
  ? '/api/image?size=' + size + '&path=' + encodeURIComponent(path) : '';

function palette(img) {
  // Un petit échantillon une fois par fond. La charte reste dorée sur les scènes neutres.
  const canvas = document.createElement('canvas');
  canvas.width = 32; canvas.height = 18;
  const ctx = canvas.getContext('2d');
  ctx.drawImage(img,0,0,32,18);
  const pixels = ctx.getImageData(0,0,32,18).data;
  const bins = Array.from({length:12},()=>0);
  for (let i=0; i<pixels.length; i+=4) {
    const [r,g,b] = pixels.subarray(i,i+3);
    const high = Math.max(r,g,b), diff = high - Math.min(r,g,b);
    if (high < 55 || diff < 28) continue;
    const hue = high === r ? (g-b)/diff : high === g ? 2+(b-r)/diff : 4+(r-g)/diff;
    bins[Math.round(hue*2+12)%12] += diff;
  }
  const peak = Math.max(...bins);
  const hue = bins.indexOf(peak)*30;
  return peak < 1300 ? '#ffbe47' : 'hsl(' + hue + ' 87% 69%)';
}

const stage = sheet.querySelector('.trailer-stage');
const trailerButton = sheet.querySelector('.trailers');
const message = sheet.querySelector('.trailer-message');
let activeItem, playback = 0, ytReady, player, timer;
function loadPlayerAPI() {
  if (window.YT?.Player) return Promise.resolve();
  if (ytReady) return ytReady;
  ytReady = new Promise((resolve,reject) => {
    const script = document.createElement('script');
    const fail = () => { clearTimeout(timeout); script.remove(); ytReady = null; reject(new Error('Lecteur indisponible')); };
    const timeout = setTimeout(fail,10000);
    window.onYouTubeIframeAPIReady = () => { clearTimeout(timeout); resolve(); };
    script.onerror = fail;
    script.src = 'https://www.youtube.com/iframe_api';
    document.head.append(script);
  });
  return ytReady;
}
function stopTrailer(error = '') {
  playback++;
  clearTimeout(timer);
  player?.destroy();
  player = null;
  stage.replaceChildren();
  stage.hidden = true;
  sheet.classList.remove('watching');
  message.textContent = error;
  trailerButton.setAttribute('aria-expanded','false');
  trailerButton.querySelector('span').textContent = error ? 'Réessayer' : 'Bande-annonce';
}
async function playTrailer() {
  if (!stage.hidden) { stopTrailer(); return; }
  const keys = activeItem.videos;
  if (!keys.length) return;
  const seq = ++playback;
  const error = 'La bande-annonce ne peut pas être lue ici pour le moment.';
  message.textContent = '';
  stage.hidden = false;
  stage.textContent = 'Chargement de la bande-annonce…';
  sheet.classList.add('watching');
  sheet.scrollTop = 0;
  trailerButton.setAttribute('aria-expanded','true');
  trailerButton.querySelector('span').textContent = 'Retour à la fiche';
  try { await loadPlayerAPI(); }
  catch { if (seq === playback) stopTrailer(error); return; }
  if (seq !== playback) return;
  function mount(index) {
    if (seq !== playback) return;
    clearTimeout(timer);
    if (index >= keys.length) { stopTrailer(error); return; }
    player?.destroy();
    const frame = document.createElement('iframe');
    frame.title = 'Bande-annonce · ' + activeItem.title;
    frame.allow = 'autoplay; encrypted-media; fullscreen; picture-in-picture';
    frame.allowFullscreen = true;
    frame.referrerPolicy = 'strict-origin-when-cross-origin';
    const params = new URLSearchParams({autoplay:1,playsinline:1,rel:0,enablejsapi:1,origin:location.origin,hl:'fr'});
    frame.src = 'https://www.youtube-nocookie.com/embed/' + keys[index] + '?' + params;
    stage.replaceChildren(frame);
    timer = setTimeout(() => { if (seq === playback) stopTrailer(error); },15000);
    try {
      player = new YT.Player(frame, { events: {
        onReady: () => { if (seq === playback && frame.isConnected) clearTimeout(timer); },
        onError: () => { if (frame.isConnected) mount(index + 1); },
      }});
    } catch { stopTrailer(error); }
  }
  mount(0);
}
trailerButton.onclick = playTrailer;
function showTitle(item, watch = false) {
  stopTrailer();
  activeItem = item;
  const img = sheet.querySelector('.detail-scene img');
  img.onload = () => sheet.style.setProperty('--tone',palette(img));
  img.onerror = () => { img.onerror = null; img.src = item.poster; };
  img.src = item.scene;
  sheet.querySelector('h2').textContent = item.title;
  sheet.querySelector('.film-meta').textContent = metadata(item);
  sheet.querySelector('.summary').textContent = item.story || 'Le résumé en français n’est pas encore disponible.';
  sheet.querySelector('.credit').textContent = item.author ? (item.kind === 'tv' ? 'Création · ' : 'Réalisation · ') + item.author : '';
  sheet.querySelector('.find-title').href = '/#/recherche/' + encodeURIComponent(item.title);
  trailerButton.hidden = !item.videos.length;
  sheet.showModal();
  sheet.scrollTop = 0;
  if (watch) playTrailer();
}
sheet.querySelector('.close-sheet').onclick = () => sheet.close();
sheet.addEventListener('close', () => { if (!sheet.open) stopTrailer(); });
sheet.addEventListener('click', event => {
  if (event.target !== sheet) return;
  const r = sheet.getBoundingClientRect();
  if (event.clientX < r.left || event.clientX > r.right || event.clientY < r.top || event.clientY > r.bottom) sheet.close();
});

function setupBill() {
  const bill = document.querySelector('.bill');
  const art = bill.querySelector('.title-art');
  const scene = bill.querySelector('.scenes');
  const player = bill.querySelector('.autoplay');
  const controls = bill.querySelector('.reel-controls');
  const cues = bill.querySelector('.cues');
  let spotlight = [], dots = [], current = -1, request = 0, visible = true, pause = motion.matches;
  const teaser = bill.querySelector('.bill-trailer');
  const wide = matchMedia('(min-width: 2100px)');
  const wings = [...bill.querySelectorAll('.wing')];
  function updateWings() {
    wings.forEach((button,i) => {
      button.hidden = !wide.matches || current < 0 || spotlight.length < 3;
      if (button.hidden) return;
      const index = (current + (i ? 1 : -1) + spotlight.length) % spotlight.length;
      const entry = spotlight[index];
      const box = button.querySelector('.wing-art');
      button.onclick = () => change(index);
      button.querySelector('strong').textContent = entry.title;
      const still = new Image();
      still.alt = '';
      still.decoding = 'async';
      still.fetchPriority = 'low';
      still.onerror = () => { still.onerror = null; still.src = entry.poster; };
      still.src = entry.scene;
      box.replaceChildren(still);
    });
  }
  const bar = document.createElement('span');
  let animation, drift;
  const sync = () => {
    const stopped = pause || document.hidden || !visible || !!document.querySelector('dialog[open]') ||
      art.matches(':hover,:focus-visible') || teaser.matches(':hover,:focus-visible') ||
      wings.some(button => button.matches(':hover,:focus-visible')) || cues.matches(':hover,:focus-visible,:has(:focus-visible)');
    for (const anim of [animation,drift]) {
      if (!anim || anim.playState === 'finished') continue;
      if (stopped) anim.pause();
      else anim.play();
    }
    player.setAttribute('aria-label', pause ? 'Faire défiler les œuvres' : 'Suspendre le défilement');
    player.title = player.getAttribute('aria-label');
    player.querySelector('use').setAttribute('href','icones.svg?v=4#' + (pause ? 'play' : 'pause'));
  };
  function setActive(index) {
    current = index;
    updateWings();
    dots.forEach((dot,i) => dot.setAttribute('aria-current', String(i === index)));
    dots[index].append(bar);
    animation?.cancel();
    drift?.cancel();
    animation = bar.animate([{transform:'scaleX(0)'},{transform:'scaleX(1)'}], {duration:10500,fill:'both'});
    if (!motion.matches) drift = scene.lastElementChild.animate([{scale:1},{scale:1.047}],{duration:11000,fill:'both',easing:'ease-out'});
    animation.onfinish = () => change((current + 1) % spotlight.length);
    sync();
  }
  function draw(item, next, logo) {
    const previous = scene.lastElementChild;
    next.alt = '';
    scene.append(next);
    requestAnimationFrame(() => next.classList.add('is-shown'));
    setTimeout(() => previous.remove(), 850);
    if (logo?.naturalWidth) {
      logo.alt = '';
      art.firstElementChild.replaceWith(logo);
    } else {
      const text = document.createElement('strong');
      text.textContent = item.title;
      art.firstElementChild.replaceWith(text);
    }
    if (!motion.matches) art.animate([{opacity:0,translate:'0 8px'},{opacity:1,translate:'none'}], {duration:420});
    art.querySelector('.bill-meta').textContent = metadata(item);
    art.setAttribute('aria-label', 'Ouvrir la fiche « ' + item.title + ' »');
    teaser.hidden = !item.videos.length;
    document.body.style.setProperty('--tone',palette(next));
  }
  async function change(index, list = spotlight, attempts = 0) {
    const seq = ++request;
    if (list === spotlight && current === index) { setActive(index); return; }
    const item = list[index];
    const next = new Image(), logo = new Image();
    next.src = item.scene;
    if (item.logo) logo.src = item.logo;
    const [image] = await Promise.allSettled([next.decode(),item.logo ? logo.decode() : null]);
    if (seq !== request) return;
    if (image.status === 'rejected') {
      if (attempts+1 < list.length) return change((index+1)%list.length,list,attempts+1);
      if (current !== -1) setActive(current);
      else if (list !== originals) change(0, originals);
      return;
    }
    if (list !== spotlight) {
      spotlight = list;
      dots = list.map((entry,i) => {
        const button = document.createElement('button');
        button.setAttribute('aria-label',entry.title);
        button.onclick = () => change(i);
        return button;
      });
      cues.replaceChildren(...dots);
      controls.hidden = list.length < 2;
    }
    draw(item,next,logo);
    setActive(index);
  }
  art.onclick = () => showTitle(spotlight[current] || originals[0]);
  teaser.onclick = () => showTitle(spotlight[current] || originals[0],true);
  player.onclick = () => { pause = !pause; sync(); };
  cues.addEventListener('keydown', event => {
    if (!['ArrowLeft','ArrowRight'].includes(event.key)) return;
    event.preventDefault();
    const index = (dots.indexOf(event.target) + (event.key === 'ArrowRight' ? 1 : -1) + dots.length) % dots.length;
    dots[index].focus();
    change(index);
  });

  motion.addEventListener('change', () => { pause = motion.matches; if (motion.matches) drift?.cancel(); sync(); });
  wide.addEventListener('change', () => { updateWings(); sync(); });
  for (const region of [controls.parentElement, ...wings]) {
    for (const event of ['pointerover','pointerout','focusin','focusout']) region.addEventListener(event, () => requestAnimationFrame(sync));
  }
  let start = null;
  bill.addEventListener('touchstart', e => { start = e.touches.length === 1 ? e.touches[0] : null; }, {passive:true});
  bill.addEventListener('touchend', e => {
    if (!start) return;
    const dx = e.changedTouches[0].clientX - start.clientX;
    const dy = e.changedTouches[0].clientY - start.clientY;
    start = null;
    if (Math.abs(dx) > Math.max(55, 2 * Math.abs(dy))) {
      change((current + (dx < 0 ? 1 : -1) + spotlight.length) % spotlight.length);
    }
  }, {passive:true});
  document.addEventListener('visibilitychange',sync);
  sheet.addEventListener('close', sync);
  document.querySelectorAll('dialog').forEach(dialog => new MutationObserver(sync).observe(dialog,{attributes:true,attributeFilter:['open']}));
  new IntersectionObserver(([entry]) => { visible = entry.isIntersecting; sync(); }).observe(bill);
  return list => change(0,list);
}

function setupShelf() {
  const rail = document.querySelector('.posters');
  const tabs = document.querySelectorAll('.switcher button');
  const [back,forward] = document.querySelectorAll('.arrows button');
  function arrows() {
    back.disabled = rail.scrollLeft < 2;
    forward.disabled = rail.scrollWidth - rail.clientWidth - rail.scrollLeft < 2;
    back.parentElement.hidden = rail.scrollWidth <= rail.clientWidth + 2;
  }
  let selection, tab = 0;
  function display(index) {
    if (!selection) return;
    tab = index;
    tabs.forEach((tab,i) => tab.setAttribute('aria-pressed',String(index === i)));
    rail.setAttribute('aria-label', tabs[index].textContent);
    rail.replaceChildren(...selection[index].map((item,i) => {
      const card = document.createElement('button');
      card.type = 'button';
      card.title = item.title;
      const poster = new Image(342,513);
      poster.alt = '';
      poster.loading = 'lazy';
      poster.src = item.poster;
      poster.onerror = () => { poster.onerror = null; poster.src = item.scene; };
      const frame = document.createElement('span');
      frame.className = 'poster-cover';
      const info = document.createElement('span');
      info.className = 'poster-info';
      info.textContent = 'Voir la fiche';
      info.setAttribute('aria-hidden','true');
      frame.append(poster,info);
      const title = document.createElement('strong'), year = document.createElement('small');
      title.textContent = item.title;
      year.textContent = [item.year,item.genre].filter(Boolean).join(' · ');
      card.append(frame,title,year);
      card.style.setProperty('--delay',Math.min(7,i)*30+'ms');
      card.onclick = () => showTitle(item);
      const cell = document.createElement('div');
      cell.className = 'poster-cell';
      cell.append(card);
      if (item.videos.length) {
        const preview = document.createElement('button');
        preview.type = 'button';
        preview.className = 'quick-trailer';
        preview.title = 'Bande-annonce · ' + item.title;
        preview.setAttribute('aria-label',preview.title);
        preview.append(document.querySelector('.bill-trailer .icon').cloneNode(true));
        preview.onclick = () => showTitle(item,true);
        cell.append(preview);
      }
      return cell;
    }));
    rail.scrollLeft = 0;
    arrows();
  }
  tabs.forEach((tab,index) => tab.onclick = () => display(index));
  function move(direction) {
    if (rail.children.length < 2) return;
    const step = rail.children[1].offsetLeft - rail.children[0].offsetLeft;
    rail.scrollBy({left:direction * step * Math.max(1,Math.floor(rail.clientWidth / step)),behavior:motion.matches ? 'instant' : 'smooth'});
  }
  back.onclick = () => move(-1);
  forward.onclick = () => move(1);
  rail.addEventListener('scroll',arrows,{passive:true});
  new ResizeObserver(arrows).observe(rail);
  rail.addEventListener('keydown', event => {
    if (event.key !== 'ArrowRight' && event.key !== 'ArrowLeft') return;
    event.preventDefault();
    const cell = event.target.closest('.poster-cell');
    const next = event.key === 'ArrowRight' ? cell?.nextElementSibling : cell?.previousElementSibling;
    next?.querySelector('button')?.focus();
  });
  return groups => { selection = groups; display(tab); };
}
function setupRegie() {
  const buttons = document.querySelectorAll('.regie-sidebar button');
  const panel = document.querySelector('.regie-overview');
  const rows = [...panel.querySelectorAll('.regie-status')];
  const sections = [
    rows.map(row => [row.querySelector('use').getAttribute('href').split('#')[1],
      row.querySelector('strong').textContent, row.querySelector('small').textContent]),
    [
      ['folder','Dossiers','Associer un dossier à une bibliothèque'],
      ['layers','Organisation','Nommer ou masquer une section'],
      ['film','Catalogue','Actualiser les fiches et les affiches'],
    ],
    [
      ['account','Profils','Créer un compte pour chaque personne'],
      ['users','Invitations','Inviter un membre à rejoindre le foyer'],
      ['folder','Autorisations','Choisir les bibliothèques accessibles'],
    ],
    [
      ['activity','Historique','Repérer les pics de charge sur 24 h'],
      ['monitor','Carte graphique','Suivre la charge et la mémoire vidéo'],
      ['server','Disques','Vérifier l’espace libre et la santé des volumes'],
    ],
  ];
  buttons.forEach((button, index) => button.addEventListener('click', () => {
    buttons.forEach(other => other.setAttribute('aria-pressed', String(button === other)));
    panel.querySelector('.regie-overview-title').textContent = button.textContent.trim();
    sections[index].forEach(([icon,title,description], i) => {
      rows[i].querySelector('use').setAttribute('href','icones.svg?v=4#' + icon);
      rows[i].querySelector('strong').textContent = title;
      rows[i].querySelector('small').textContent = description;
    });
    if (!motion.matches) panel.animate([{opacity:.3,translate:'4px'},{opacity:1,translate:'none'}], {duration:220});
  }));
}
function startCinema() {
  const bill = setupBill(), shelf = setupShelf();
  const heading = document.querySelector('#shelf-title');
  const updated = document.querySelector('.refreshed');
  const photos = document.querySelectorAll('.library-wall img');
  let stamp, timeout, refreshing = false;
  const backup = () => { if (!stamp) { bill(originals); shelf(fallback); } };
  const slow = setTimeout(backup,2200);
  function publish(data) {
    const groups = [data.movie,data.tv].map(group => group.map(item => ({
      ...item, scene:imageURL(item.scene,'w1280'), logo:imageURL(item.logo,'w500'),
      poster:imageURL(item.poster,'w342'), videos:(item.videos || []).filter(k => /^[\w-]{11}$/.test(k))
    })).filter(item => item.title && item.scene && item.poster));
    if (groups.some(group => !group.length)) return false;
    const all = groups[0].flatMap((item,i) => [item,groups[1][i]]).filter(Boolean);
    const featured = all.filter(item => item.logo && item.videos.length);
    const list = featured.length >= 3 ? featured : all;
    if (stamp !== data.updated) {
      if (sheet.open || document.activeElement?.closest('.posters,.cues')) return false;
      stamp = data.updated;
      bill(list.slice(0,7));
      shelf(groups);
      photos.forEach((img,i) => { img.src = all[(i+6)%all.length].poster; });
    }
    heading.textContent = data.stale ? 'Tendances TMDB' : 'Tendances du jour';
    const date = new Date(stamp*1000);
    updated.dateTime = date.toISOString();
    updated.textContent = (data.stale ? 'Dernière sélection du ' : 'TMDB · ') +
      date.toLocaleString('fr-CA',{month:'short',day:'numeric',hour:'2-digit',minute:'2-digit'});
    updated.hidden = false;
    return true;
  }
  async function refresh() {
    if (refreshing || document.hidden) return;
    clearTimeout(timeout);
    refreshing = true;
    let delay = 300000;
    try {
      const result = await fetch('/api/public/cinema',{credentials:'omit',signal:AbortSignal.timeout(10000)});
      if (!result.ok) throw new Error();
      const data = await result.json();
      if (data.refreshing) delay = 12000;
      if (data.movie?.length && data.tv?.length && publish(data)) {
        clearTimeout(slow);
        if (!data.stale) delay = Math.min(1800000,Math.max(60000,data.updated*1000+21600000-Date.now()));
      } else if (data.movie?.length) delay = 30000;
    } catch { /* La sélection locale reste utilisable sans Internet. */ }
    finally {
      refreshing = false;
      timeout = setTimeout(refresh,delay);
    }
  }
  document.addEventListener('visibilitychange', () => { if (!document.hidden) refresh(); });
  refresh();
}
setupRegie();
startCinema();
