'use strict';

const offline = window.cinevaultOffline;
const $ = id => document.getElementById(id);
const labels = { movie: 'Film', episode: 'Épisode', music: 'Musique' };
const rows = new Map();
let current = null;
let model = { items: [] };

function element(tag, text, className) {
  const node = document.createElement(tag);
  if (text) node.textContent = text;
  if (className) node.className = className;
  return node;
}

function button(label, callback, className) {
  const node = element('button', label, className);
  node.type = 'button';
  node.addEventListener('click', callback);
  return node;
}

function time(seconds) {
  const h = Math.floor(seconds / 3600);
  const m = Math.floor(seconds / 60) % 60;
  const s = String(Math.floor(seconds) % 60).padStart(2, '0');
  return h ? `${h}:${String(m).padStart(2, '0')}:${s}` : `${m}:${s}`;
}

function size(bytes) {
  const gb = bytes >= 1024 ** 3;
  const quantity = new Intl.NumberFormat(window.CvDeskI18n?.en ? 'en-CA' : 'fr-CA', { maximumFractionDigits: 1 }).format(bytes / 1024 ** (gb ? 3 : 2));
  const units = window.CvDeskI18n?.en ? ['GiB', 'MiB'] : ['Gio', 'Mio'];
  return `${quantity} ${gb ? units[0] : units[1]}`;
}

function itemStatus(item) {
  switch (item.state) {
    case 'ready':
      return [size(item.total), item.position ? `Reprendre à ${time(item.position)}` : '',
        item.subtitleWarning ? 'Certains sous-titres sont indisponibles.' : ''].filter(Boolean).join(' · ');
    case 'preparing': return 'Préparation du MP4 sur le serveur…';
    case 'subtitles': return 'Récupération des sous-titres…';
    case 'downloading': return item.total ? `${size(item.bytes)} sur ${size(item.total)}` : 'Démarrage du téléchargement…';
    case 'error': return item.error || 'Téléchargement en échec.';
    case 'unavailable': return 'Reconnecte le disque qui contient ce fichier.';
    default: return model.online ? 'En attente' : 'En attente d’une connexion au serveur';
  }
}

function report(message) { $('message').textContent = message; }

async function remove(item) {
  const ready = item.state === 'ready';
  if (ready && !confirm(`Supprimer la copie hors ligne de « ${item.title} » ?`)) return;
  if (current?.item.key === item.key) closePlayer();
  try {
    if (!await offline.remove(item.key)) report('Le téléchargement a déjà été retiré.');
    else report(ready ? 'Copie locale supprimée.' : 'Téléchargement annulé.');
  } catch { report('Impossible de retirer ce téléchargement. Réessaie une fois la lecture fermée.'); }
}

function createRow(item) {
  const node = element('li');
  const meta = element('div', '', 'meta');
  const heading = element('strong');
  const detail = element('small');
  const status = element('small');
  const progress = element('progress');
  progress.setAttribute('aria-label', 'Avancement du téléchargement');
  meta.append(heading, detail, status, progress);
  const actions = element('div', '', 'actions');
  const row = { node, heading, detail, status, progress, actions, item };
  node.append(meta, actions);
  return row;
}

function updateRow(row, item) {
  row.item = item;
  row.heading.textContent = item.title;
  row.detail.textContent = [labels[item.kind], item.info].filter(Boolean).join(' · ');
  row.status.textContent = itemStatus(item);
  row.progress.hidden = item.state !== 'downloading';
  if (item.total) { row.progress.max = item.total; row.progress.value = item.bytes; }
  else row.progress.removeAttribute('value');
  const signature = `${item.state}:${item.state === 'ready' && item.position > 0}:${model.online}:${model.moving}`;
  if (row.signature === signature) return;
  row.signature = signature;
  row.actions.replaceChildren();
  if (item.state === 'unavailable' || model.moving) return;
  if (item.state === 'ready') {
    row.actions.append(button(item.position ? 'Reprendre' : 'Lire', () => play(row.item), 'play'));
    if (item.position) row.actions.append(button('Depuis le début', () => play(row.item, true)));
  }
  if (item.state === 'error') {
    const retry = button('Réessayer', async () => {
      try {
        const result = await offline.retry(row.item.key);
        if (!result.ok) report(result.error);
      } catch { report('Impossible de relancer le téléchargement.'); }
    });
    retry.disabled = !model.online;
    row.actions.append(retry);
  }
  row.actions.append(button(item.state === 'ready' || item.state === 'error' ? 'Supprimer' : 'Annuler', () => remove(row.item)));
}

function render(state = model) {
  if (!state) return;
  model = state;
  $('account').textContent = state.name || '';
  const pending = state.pending ? ` · ${state.pending} progression${state.pending === 1 ? '' : 's'} à synchroniser` : '';
  $('status').textContent = state.name ? `${state.online ? 'Serveur connecté' : 'Lecture hors ligne'}${pending}` : '';
  $('storage-path').textContent = state.storagePath || '';
  $('storage-free').textContent = state.freeSpace == null ? 'Espace disponible inconnu' : `${size(state.freeSpace)} libres`;
  $('choose-storage').disabled = state.moving;
  $('default-storage').hidden = !state.customStorage;
  $('default-storage').disabled = state.moving;
  $('move-storage').hidden = !state.movable && !state.moving;
  $('move-storage').disabled = state.moving;
  if (state.moving) $('storage-status').textContent = 'Copie et vérification des téléchargements…';
  const entries = state.items.filter(item => $('kind').value === 'all' || item.kind === $('kind').value);
  $('empty').textContent = entries.length ? '' : state.name ? 'Aucun téléchargement dans cette catégorie.' :
    'Connecte-toi à CinéVault puis utilise « Télécharger hors ligne » sur un film, un épisode ou un morceau.';
  for (const [key, row] of rows) {
    if (entries.some(item => item.key === key)) continue;
    row.node.remove();
    rows.delete(key);
  }
  for (const item of entries) {
    let row = rows.get(item.key);
    if (!row) {
      row = createRow(item);
      rows.set(item.key, row);
      $('items').append(row.node);
    }
    updateRow(row, item);
  }
}

async function changeStorage(action) {
  const status = $('storage-status');
  if (action === 'move' && current) {
    status.textContent = 'Ferme la lecture hors ligne avant de déplacer les fichiers.';
    return;
  }
  status.textContent = '';
  try {
    const result = await offline.storage(action);
    if (result.error) status.textContent = result.error;
    else if (action === 'move') {
      status.textContent = result.oldCopies ? 'Fichiers déplacés. Certaines anciennes copies sont encore présentes.' :
        `${result.moved} téléchargement${result.moved === 1 ? '' : 's'} déplacé${result.moved === 1 ? '' : 's'}.`;
    }
  } catch { status.textContent = 'Impossible de modifier l’emplacement des téléchargements.'; }
}

$('choose-storage').addEventListener('click', () => changeStorage('choose'));
$('default-storage').addEventListener('click', () => changeStorage('default'));
$('move-storage').addEventListener('click', () => changeStorage('move'));

function savePlayback(finished = false) {
  if (!current?.started || !Number.isFinite(current.media.duration)) return;
  const { item, media, playback, listened } = current;
  const position = finished ? media.duration : media.currentTime;
  if (!finished && Math.floor(position) === current.lastSaved) return;
  if (media.ended && !finished) return;
  current.lastSaved = Math.floor(position);
  offline.record({ key: item.key, position, duration: media.duration, finished, playback, listened });
}

function closePlayer() {
  if (!current) return;
  savePlayback();
  current.media.pause();
  current = null;
  $('media').replaceChildren();
  $('player').hidden = true;
}

function play(item, fromStart = false) {
  closePlayer();
  report('');
  $('player-title').textContent = item.title;
  $('player-message').textContent = '';
  const media = element(item.kind === 'music' ? 'audio' : 'video');
  media.src = item.src;
  media.controls = true;
  media.autoplay = true;
  media.preload = 'auto';
  for (const subtitle of item.subtitles) {
    const track = element('track');
    track.kind = 'subtitles';
    track.label = subtitle.label;
    track.srclang = subtitle.lang;
    track.src = subtitle.src;
    media.append(track);
  }
  const playback = { item, media, playback: crypto.randomUUID(), started: false, listened: 0, lastTime: 0, lastSaved: -1 };
  current = playback;
  media.addEventListener('loadedmetadata', () => {
    if (!fromStart && item.position > 0 && item.position < media.duration - 2) media.currentTime = item.position;
  });
  media.addEventListener('playing', () => { playback.started = true; playback.lastTime = media.currentTime; });
  media.addEventListener('timeupdate', () => {
    const elapsed = media.currentTime - playback.lastTime;
    if (!media.seeking && !media.paused && elapsed > 0 && elapsed < 2) playback.listened += elapsed;
    playback.lastTime = media.currentTime;
    if (current === playback && Math.abs(media.currentTime - playback.lastSaved) >= 4) savePlayback();
  });
  for (const event of ['pause', 'seeked']) {
    media.addEventListener(event, () => { if (current === playback) savePlayback(); });
  }
  media.addEventListener('ended', () => { if (current === playback) savePlayback(true); });
  media.addEventListener('error', () => {
    if (current === playback) $('player-message').textContent = 'Ce fichier ne peut pas être lu. Supprime la copie puis télécharge-la de nouveau.';
  });
  $('media').append(media);
  $('player').hidden = false;
  $('close-player').focus({ preventScroll: true });
}

$('close-player').addEventListener('click', closePlayer);
$('kind').addEventListener('change', () => render());
window.addEventListener('pagehide', () => savePlayback());
offline.onState(render);
offline.getState().then(render);
