'use strict';

const { createHash, randomUUID } = require('node:crypto');
const fs = require('node:fs');
const fsp = require('node:fs/promises');
const path = require('node:path');
const { Readable, Transform } = require('node:stream');
const { pipeline } = require('node:stream/promises');

const LIMIT = 16 * 1024 ** 3;
const SUBTITLE_LIMIT = 12 * 1024 ** 2;
const KINDS = ['movie', 'episode', 'music'];
const KEY = /^[a-f0-9]{64}$/;
const hash = value => createHash('sha256').update(value).digest('hex');
const text = (value, max) => typeof value === 'string' ? value.trim().slice(0, max) : '';
const url = (route, ref) => `${route}?path=${encodeURIComponent(ref)}`;
const musicProgressRoute = id => `/api/music/offline-progress/${encodeURIComponent(id)}`;
const progressRoute = item => item.kind === 'music' ? musicProgressRoute(item.ref)
  : url(`/api/${item.kind === 'episode' ? 'series' : 'movies'}/progress`, item.ref);

function writeJSON(file, value) {
  fs.mkdirSync(path.dirname(file), { recursive: true });
  const temp = `${file}.tmp`;
  fs.writeFileSync(temp, JSON.stringify(value), { encoding: 'utf8', mode: 0o600 });
  fs.renameSync(temp, file);
}

function readJSON(file, fallback) {
  try { return JSON.parse(fs.readFileSync(file, 'utf8')); }
  catch { return fallback; }
}

async function digest(file) {
  const sum = createHash('sha256');
  for await (const chunk of fs.createReadStream(file)) sum.update(chunk);
  return sum.digest('hex');
}

async function copyVerified(source, destination) {
  const temp = path.join(path.dirname(destination), randomUUID() + '.moving');
  try {
    if (fs.existsSync(destination)) {
      if (await digest(source) !== await digest(destination)) throw fail('Un fichier différent existe déjà dans le dossier de destination.');
      return;
    }
    await fsp.copyFile(source, temp, fs.constants.COPYFILE_EXCL);
    if (await digest(source) !== await digest(temp)) throw fail('La copie n’a pas passé la vérification.');
    try { await fsp.link(temp, destination); }
    catch (error) {
      if (!['EPERM', 'ENOTSUP', 'ENOSYS', 'EXDEV'].includes(error.code)) throw error;
      await fsp.copyFile(temp, destination, fs.constants.COPYFILE_EXCL);
      if (await digest(temp) !== await digest(destination)) {
        await fsp.unlink(destination);
        throw fail('La copie n’a pas passé la vérification.');
      }
    }
  } finally { await fsp.unlink(temp).catch(error => { if (error.code !== 'ENOENT') throw error; }); }
}

function normalizeItem(input) {
  const kind = input?.kind;
  const ref = text(input?.ref, 4096);
  const title = text(input?.title, 400);
  if (!KINDS.includes(kind) || !ref || !title || /[\u0000-\u001f]/.test(ref)) return null;
  if (kind === 'music' && !/^[A-Za-z0-9_-]{1,160}$/.test(ref)) return null;
  return { kind, ref, title, info: text(input.info, 400),
    key: hash(`${kind}:${kind === 'music' ? ref : ref.toLowerCase()}`) };
}

function parseRange(range, size) {
  if (!range) return { start: 0, end: size - 1, partial: false };
  const match = /^bytes=(\d*)-(\d*)$/.exec(range);
  if (!match || !size || (!match[1] && !match[2])) return null;
  const start = match[1] ? Number(match[1]) : Math.max(0, size - Number(match[2]));
  const end = match[1] && match[2] ? Math.min(size - 1, Number(match[2])) : size - 1;
  if (!Number.isSafeInteger(start) || !Number.isSafeInteger(end) || start > end || start >= size) return null;
  return { start, end, partial: true };
}

function fail(message, retry = false) {
  return Object.assign(new Error(message), { visible: true, retry });
}

function savedProgress(payload) {
  return { position: Number(payload.position) || 0, duration: Number(payload.duration) || 0,
    finished: !!payload.finished, updated: Math.round(Number(payload.updated_at) * 1000) || 0 };
}

class OfflineLibrary {
  constructor(folder, fetcher, onChange) {
    this.folder = folder;
    this.fetcher = fetcher;
    this.onChange = onChange;
    this.selectionFile = path.join(folder, 'selection.json');
    this.storageFile = path.join(folder, 'download-storage.json');
    const storage = readJSON(this.storageFile, null);
    this.storageFolders = Object.fromEntries(Object.entries(storage?.folders || {}).filter(([key, directory]) =>
      KEY.test(key) && typeof directory === 'string' && path.isAbsolute(directory)));
    this.storage = Object.hasOwn(this.storageFolders, storage?.current) ? storage.current : '';
    const saved = readJSON(this.selectionFile, null);
    this.select(KEY.test(saved?.key || '') ? saved : null);
  }

  select(selection) {
    if ((this.selection?.key ?? null) === (selection?.key ?? null)) return;
    this.active?.controller.abort();
    this.session = null;
    this.selection = selection;
    this.catalog = selection && readJSON(this.indexFile, { items: {}, progress: {}, listens: {} });
    if (this.catalog) {
      this.catalog.progress ||= {};
      this.catalog.listens ||= {};
      for (const entry of Object.values(this.catalog.progress)) {
        if (entry.kind === 'music' && !entry.musicSync) {
          entry.musicSync = true;
          entry.pending = true;
        }
      }
      for (const item of Object.values(this.catalog.items)) {
        if (['preparing', 'downloading', 'subtitles'].includes(item.state)) item.state = 'queued';
        if (item.state === 'ready' && this.storageAvailable(item.storage) && !fs.existsSync(this.mediaPath(item.key))) {
          item.state = 'error';
          item.error = 'Le fichier n’est plus présent sur cet ordinateur.';
        }
      }
    }
    this.onChange?.();
  }

  get accountFolder() { return path.join(this.folder, this.selection.key); }
  get indexFile() { return path.join(this.accountFolder, 'library.json'); }
  get storagePath() { return this.storageFolders[this.storage] || this.folder; }

  storageAvailable(storage) { return !storage || fs.existsSync(this.storageFolders[storage] || ''); }

  mediaFolder(item) {
    const root = item?.storage && this.storageFolders[item.storage];
    return root ? path.join(root, this.selection.key) : this.accountFolder;
  }

  mediaPath(key) { return path.join(this.mediaFolder(this.catalog?.items[key]), `${key}.media`); }

  setStorage(directory) {
    if (this.moving) throw fail('Attends la fin du déplacement.');
    const folders = {...this.storageFolders};
    let current = '';
    if (directory) {
      const root = path.join(fs.realpathSync(directory), 'CineVault hors ligne');
      fs.mkdirSync(root, {recursive: true});
      const probe = fs.mkdtempSync(path.join(root, '.write-test-'));
      fs.rmdirSync(probe);
      current = hash(process.platform === 'win32' ? root.toLowerCase() : root);
      folders[current] = root;
    }
    writeJSON(this.storageFile, {current, folders});
    this.storage = current;
    this.storageFolders = folders;
    this.volume = null;
    this.onChange?.();
  }

  freeSpace() {
    if (!this.volume || Date.now() >= this.volume.expires) {
      let bytes = null;
      try {
        const root = this.storage || fs.existsSync(this.folder) ? this.storagePath : path.dirname(this.folder);
        const stat = fs.statfsSync(root);
        bytes = stat.bavail * stat.bsize;
      } catch {}
      this.volume = {bytes, expires: Date.now() + 5000};
    }
    return this.volume.bytes;
  }

  async moveReady() {
    if (this.moving || this.active) throw fail('Attends la fin du téléchargement ou du déplacement en cours.');
    if (!this.catalog) throw fail('Ouvre d’abord ton compte CinéVault.');
    const catalog = this.catalog;
    const items = Object.values(catalog.items).filter(item => item.state === 'ready' && (item.storage || '') !== this.storage);
    const bytes = items.reduce((total, item) => total + item.total, 0);
    if (items.length && (!this.storageAvailable(this.storage) || this.freeSpace() < bytes)) {
      throw fail('Le disque de destination est indisponible ou manque d’espace.');
    }
    const destination = this.mediaFolder({storage: this.storage});
    let moved = 0, oldCopies = 0;
    this.moving = true;
    this.onChange?.();
    try {
      await fsp.mkdir(destination, {recursive: true});
      for (const item of items) {
        if (this.catalog !== catalog) throw fail('Le compte a changé pendant le déplacement.');
        const previous = item.storage;
        if (!this.storageAvailable(previous)) throw fail('Reconnecte le disque des téléchargements existants.');
        const source = this.mediaFolder(item);
        const files = [`${item.key}.media`, ...(item.subtitles || []).map((_, index) => `${item.key}.${index}.vtt`)];
        for (const file of files) await copyVerified(path.join(source, file), path.join(destination, file));
        if (this.catalog !== catalog) throw fail('Le compte a changé pendant le déplacement.');
        item.storage = this.storage;
        try { this.save(); }
        catch (error) { item.storage = previous; throw error; }
        ++moved;
        for (const file of files) {
          try { await fsp.unlink(path.join(source, file)); }
          catch (error) { if (error.code !== 'ENOENT') ++oldCopies; }
        }
      }
      return {moved, oldCopies};
    } catch (error) {
      return {moved, oldCopies, error: error.visible ? error.message : 'Vérifie l’accès et l’espace disponible sur les deux disques.'};
    } finally {
      this.moving = false;
      this.volume = null;
      this.onChange?.();
      this.work();
    }
  }

  setSession(base, token, user, serverId) {
    const key = hash(`${serverId || new URL(base).origin}:${user.id}`);
    const selection = { key, name: text(user.display_name || user.username, 80) };
    this.select(selection);
    this.session = { base, token, key };
    writeJSON(this.selectionFile, selection);
    this.sync();
    this.work();
  }

  disconnect() {
    this.session = null;
    this.active?.controller.abort();
  }

  forget() {
    this.disconnect();
    this.select(null);
    fs.rmSync(this.selectionFile, { force: true });
  }

  save() {
    writeJSON(this.indexFile, this.catalog);
    this.onChange?.();
  }

  view() {
    const mounted = new Map();
    const items = Object.values(this.catalog?.items || {}).map(item => {
      const entry = this.catalog.progress[item.key];
      if (!mounted.has(item.storage)) mounted.set(item.storage, this.storageAvailable(item.storage));
      const state = item.state === 'ready' && !mounted.get(item.storage) ? 'unavailable' : item.state;
      return { key: item.key, kind: item.kind, title: item.title, info: item.info, state,
        bytes: item.bytes, total: item.total, error: item.error, subtitleWarning: item.subtitleWarning,
        position: entry?.finished ? 0 : (entry?.position || 0), duration: entry?.duration || 0,
        subtitles: state === 'ready' ? (item.subtitles || []).map((sub, index) => ({
          label: sub.label, lang: sub.lang, src: `cinevault://app/media/${item.key}/sub/${index}`,
        })) : [],
        src: state === 'ready' ? `cinevault://app/media/${item.key}` : '',
      };
    });
    return { name: this.selection?.name || '', items, online: !!this.session, storagePath: this.storagePath,
      customStorage: !!this.storage, freeSpace: this.freeSpace(), moving: !!this.moving,
      movable: Object.values(this.catalog?.items || {}).some(item => item.state === 'ready' && (item.storage || '') !== this.storage),
      pending: Object.values(this.catalog?.progress || {}).filter(p => p.pending).length +
        Object.keys(this.catalog?.listens || {}).length };
  }

  enqueue(input) {
    const item = normalizeItem(input);
    if (!item || !this.session || !this.catalog) return { ok: false, error: 'Connecte-toi avant de télécharger.' };
    const old = this.catalog.items[item.key];
    if (old && old.state !== 'error') return { ok: true, state: old.state };
    if (!old && Object.keys(this.catalog.items).length >= 1000) {
      return { ok: false, error: 'Supprime un téléchargement avant d’en ajouter un autre.' };
    }
    this.catalog.items[item.key] = { ...item, storage: this.storage, state: 'queued', bytes: 0, total: 0 };
    this.save();
    this.work();
    return { ok: true, state: 'queued' };
  }

  retry(key) {
    const item = this.catalog?.items[key];
    return item ? this.enqueue(item) : { ok: false, error: 'Téléchargement introuvable.' };
  }

  remove(key) {
    const item = this.catalog?.items[key];
    if (!item || !KEY.test(key) || this.moving || !this.storageAvailable(item.storage)) return false;
    if (this.active?.key === key && this.active.session.key === this.selection.key) this.active.controller.abort();
    fs.rmSync(this.mediaPath(key), { force: true });
    for (let index = 0; index < (item.subtitles?.length || 0); index++) {
      fs.rmSync(path.join(this.mediaFolder(item), `${key}.${index}.vtt`), { force: true });
    }
    delete this.catalog.items[key];
    const saved = this.catalog.progress[key];
    if (saved && !saved.pending) delete this.catalog.progress[key];
    this.save();
    return true;
  }

  async request(route, session, { signal, method = 'GET', body, timeout = 25000, streamed = false } = {}) {
    const target = new URL(route, session.base);
    if (target.origin !== session.base || !target.pathname.startsWith('/api/')) throw fail('Adresse de téléchargement invalide.');
    const headerTimeout = new AbortController();
    const timer = setTimeout(() => headerTimeout.abort(), timeout);
    timer.unref();
    try {
      return await this.fetcher(target.href, { method, redirect: 'error',
        signal: signal ? AbortSignal.any([signal, headerTimeout.signal]) : headerTimeout.signal,
        headers: { 'X-Auth-Token': session.token, ...(body ? { 'Content-Type': 'application/json' } : {}) },
        body: body ? JSON.stringify(body) : undefined,
      });
    } catch (error) {
      if (signal?.aborted) throw error;
      throw fail('Connexion interrompue. Le téléchargement reprendra.', true);
    } finally { if (streamed) clearTimeout(timer); }
  }

  async checked(response) {
    if (response.ok) return response;
    await response.body?.cancel().catch(() => {});
    if (response.status === 401) throw fail('Ta session a expiré. Reconnecte-toi au serveur.');
    if (response.status === 403) throw fail('Ton compte n’a pas accès à ce fichier.');
    if (response.status === 404) throw fail('Le serveur ne trouve plus ce fichier.');
    throw fail('Le serveur n’a pas pu préparer ce téléchargement. Réessaie plus tard.');
  }

  async getMedia(item, session, signal) {
    const music = item.kind === 'music';
    const route = music ? `/api/music/download/${encodeURIComponent(item.ref)}?q=normal`
      : `${url('/api/download', item.ref)}&format=mp4`;
    let response;
    const until = Date.now() + 3.5 * 3600 * 1000;
    while (Date.now() < until) {
      response = await this.request(route, session, { signal, timeout: music ? 150000 : 30000, streamed: true });
      if (response.status !== 202) break;
      await response.body?.cancel().catch(() => {});
      item.state = 'preparing';
      this.onChange?.();
      await new Promise((resolve, reject) => {
        const done = () => { signal.removeEventListener('abort', abort); resolve(); };
        const ms = Math.max(3000, Math.min(15000, (Number(response.headers.get('retry-after')) || 5) * 1000));
        const timer = setTimeout(done, ms);
        const abort = () => { clearTimeout(timer); reject(signal.reason); };
        if (signal.aborted) abort();
        else signal.addEventListener('abort', abort, { once: true });
      });
    }
    if (!response || response.status === 202) throw fail('La préparation vidéo prend trop de temps. Réessaie plus tard.');
    await this.checked(response);
    const mime = (response.headers.get('content-type') || '').split(';', 1)[0].trim().toLowerCase();
    if (music ? !/^audio\/(mp4|aac|mpeg|flac|ogg|wav|x-wav|opus)$/.test(mime)
      : mime !== 'video/mp4' || response.headers.get('x-cinevault-offline') !== 'mp4') {
      await response.body?.cancel().catch(() => {});
      throw fail(music ? 'Ce format audio ne peut pas être lu hors ligne.' : 'Le serveur doit fournir un MP4 compatible pour ce titre.');
    }
    return { response, mime };
  }

  async getSubtitles(item, session, signal, folder) {
    const results = [];
    let warning = false;
    try {
      const response = await this.checked(await this.request(url('/api/subtitles', item.ref), session, { signal }));
      const tracks = await response.json();
      if (!Array.isArray(tracks)) return { results, warning: true };
      for (const track of tracks.slice(0, 24)) {
        const source = typeof track.url === 'string' && track.url.startsWith('/api/subtitle?') && track.url;
        if (!source || source.length > 16000) continue;
        try {
          const response = await this.checked(await this.request(source, session, { signal, timeout: 90000 }));
          const chunks = [];
          let size = 0;
          for await (const chunk of Readable.fromWeb(response.body)) {
            size += chunk.length;
            if (size > SUBTITLE_LIMIT) throw fail('Sous-titres trop volumineux.');
            chunks.push(chunk);
          }
          const body = Buffer.concat(chunks).toString('utf8').replace(/^\uFEFF/, '');
          if (!/^WEBVTT(?:\s|$)/.test(body) || !body.includes('-->')) { warning = true; continue; }
          const lang = text(track.lang || track.language, 30).toLowerCase();
          const file = `${item.key}.${results.length}.vtt`;
          fs.writeFileSync(path.join(folder, file), body, 'utf8');
          results.push({ file, label: text(track.label || track.name, 100) || 'Sous-titres',
            lang: /^[a-z]{2,3}(?:-[a-z0-9]{2,8})?$/.test(lang) ? lang : 'und' });
        } catch { if (signal.aborted) throw signal.reason; warning = true; }
      }
    } catch { if (signal.aborted) throw signal.reason; warning = true; }
    return { results, warning };
  }

  async work() {
    if (this.active || this.moving || !this.session || !this.catalog) return;
    const session = this.session;
    const catalog = this.catalog;
    const item = Object.values(catalog.items).find(candidate => candidate.state === 'queued');
    if (!item) return;
    const folder = this.mediaFolder(item);
    const controller = new AbortController();
    const { signal } = controller;
    this.active = { controller, session, key: item.key };
    const temp = path.join(folder, `${item.key}.part`);
    let retry = false;
    let stallTimer;
    let subtitles = [];
    try {
      if (!this.storageAvailable(item.storage)) throw fail('Reconnecte le disque de téléchargement ou choisis un autre emplacement.');
      fs.mkdirSync(folder, {recursive: true});
      item.state = 'downloading';
      this.save();
      const { response, mime } = await this.getMedia(item, session, signal);
      const total = Number(response.headers.get('content-length'));
      if (!response.body || !Number.isSafeInteger(total) || total <= 0 || total > LIMIT) {
        await response.body?.cancel().catch(() => {});
        throw fail('Taille de téléchargement inconnue ou supérieure à 16 Gio.');
      }
      const volume = fs.statfsSync(folder);
      if (volume.bavail * volume.bsize < total + 512 * 1024 ** 2) {
        await response.body.cancel().catch(() => {});
        throw fail('Il manque de l’espace disque pour ce téléchargement.');
      }
      item.state = 'downloading';
      item.total = total;
      item.bytes = 0;
      this.onChange?.();
      let announced = 0;
      const watchTransfer = () => {
        clearTimeout(stallTimer);
        stallTimer = setTimeout(() => controller.abort(), 45000);
      };
      watchTransfer();
      const count = new Transform({ transform: (chunk, _encoding, callback) => {
        watchTransfer();
        item.bytes += chunk.length;
        if (item.bytes > total) return callback(fail('Le serveur a envoyé un fichier incomplet ou incorrect.'));
        if (Date.now() - announced >= 400) {
          announced = Date.now();
          this.onChange?.();
        }
        callback(null, chunk);
      } });
      await pipeline(Readable.fromWeb(response.body), count, fs.createWriteStream(temp), { signal });
      clearTimeout(stallTimer);
      if (item.bytes !== total) throw fail('Le téléchargement est incomplet. Réessaie.', true);
      if (item.kind !== 'music') {
        item.state = 'subtitles';
        this.onChange?.();
        const saved = await this.getSubtitles(item, session, signal, folder);
        subtitles = saved.results;
        item.subtitleWarning = saved.warning;
      }
      if (!catalog.progress[item.key]) {
        try {
          const response = await this.checked(await this.request(progressRoute(item), session, { signal, timeout: 7000 }));
          const remote = await response.json();
          catalog.progress[item.key] = { ...savedProgress(remote), ref: item.ref, kind: item.kind, musicSync: item.kind === 'music' };
        } catch { if (signal.aborted) throw signal.reason; }
      }
      if (signal.aborted) throw signal.reason;
      fs.renameSync(temp, path.join(folder, `${item.key}.media`));
      Object.assign(item, { state: 'ready', mime, subtitles });
      this.save();
    } catch (error) {
      if (catalog.items[item.key] === item) {
        retry = !!error.retry || signal.aborted;
        item.state = retry ? 'queued' : 'error';
        item.error = retry ? '' : (error.visible ? error.message : 'Le téléchargement a été interrompu. Réessaie.');
        item.bytes = 0;
        if (this.catalog === catalog) this.save();
      }
    } finally {
      clearTimeout(stallTimer);
      try { fs.rmSync(temp, { force: true }); } catch {}
      if (item.state !== 'ready') {
        for (const sub of subtitles) {
          try { fs.rmSync(path.join(folder, sub.file), { force: true }); } catch {}
        }
      }
      this.active = null;
      if (retry && this.session?.key === session.key) setTimeout(() => this.work(), 10000).unref();
      else this.work();
    }
  }

  progress(input) {
    const item = this.catalog?.items[input?.key];
    if (item?.state !== 'ready') return false;
    const duration = Math.floor(Number(input.duration));
    const position = Math.min(duration, Math.max(0, Math.floor(Number(input.position))));
    if (!Number.isFinite(duration) || duration < 1 || !Number.isFinite(position)) return false;
    const before = this.catalog.progress[item.key];
    const updated = Math.max(Date.now(), (before?.updated || 0) + 1);
    this.catalog.progress[item.key] = { ref: item.ref, kind: item.kind, position, duration, updated,
      finished: !!input.finished, pending: true, musicSync: item.kind === 'music' };
    const playback = text(input.playback, 54);
    if (item.kind === 'music' && /^[a-z0-9-]+$/i.test(playback) && (Number(input.listened) >= 10 || input.finished)) {
      item.reported || (item.reported = []);
      if (!item.reported.includes(playback)) {
        item.reported = [...item.reported.slice(-10), playback];
        this.catalog.listens[playback] = item.ref;
      }
    }
    this.save();
    this.sync();
    return true;
  }

  async musicResume(id) {
    if (!this.session || !this.catalog || typeof id !== 'string' || !/^[A-Za-z0-9_-]{1,160}$/.test(id)) return 0;
    const scope = this.session.key;
    const key = hash(`music:${id}`);
    let remote = { updated: 0 };
    try {
      const response = await this.checked(await this.request(musicProgressRoute(id), this.session));
      remote = savedProgress(await response.json());
    } catch { /* a newer valid local resume can still be used */ }
    if (scope !== this.session?.key) return 0;
    const local = this.catalog.progress[key];
    const entry = local && local.updated > remote.updated ? local : remote;
    return entry.finished ? 0 : entry.position || 0;
  }

  async sync() {
    if (this.syncing || !this.session || !this.catalog) return;
    const session = this.session;
    const catalog = this.catalog;
    this.syncing = true;
    try {
      for (const [key, progress] of Object.entries(catalog.progress)) {
        if (this.session?.key !== session.key) break;
        if (!progress.pending) continue;
        const result = await this.request(progressRoute(progress), session, { method: 'POST',
          body: { position: progress.position, duration: progress.duration, client_ts: progress.updated / 1000,
            finished: progress.finished, playing: false } });
        if (progress.kind === 'music' && result.status === 404) {
          await result.body?.cancel().catch(() => {});
          continue;
        }
        await this.checked(result);
        const saved = await result.json();
        if (saved.ok !== true) break;
        if (this.catalog !== catalog || catalog.progress[key] !== progress) continue;
        if (!catalog.items[key]) delete catalog.progress[key];
        else if (saved.applied === false) Object.assign(progress, savedProgress(saved), { pending: false });
        else progress.pending = false;
        this.save();
      }
      for (const [playback, id] of Object.entries(catalog.listens)) {
        if (this.session?.key !== session.key) break;
        const result = await this.checked(await this.request('/api/music/played', session, { method: 'POST',
          body: { id, session_id: playback } }));
        if ((await result.json()).ok !== true) break;
        if (this.catalog !== catalog) break;
        delete catalog.listens[playback];
        this.save();
      }
    } catch {
      // Leave unacknowledged entries on disk for the next successful connection.
    } finally { this.syncing = false; }
  }

  file(request, pathname) {
    const match = /^\/media\/([a-f0-9]{64})(?:\/sub\/(0|[1-9]\d?))?$/.exec(pathname);
    const item = match && this.catalog?.items[match[1]];
    if (item?.state !== 'ready' || !['GET', 'HEAD'].includes(request.method)) return new Response(null, { status: 404 });
    const subtitle = match[2] === undefined ? null : item.subtitles?.[Number(match[2])];
    if (match[2] !== undefined && !subtitle) return new Response(null, { status: 404 });
    if (!this.storageAvailable(item.storage)) return new Response(null, { status: 404 });
    const file = subtitle ? path.join(this.mediaFolder(item), subtitle.file) : this.mediaPath(item.key);
    let size;
    try { size = fs.statSync(file).size; } catch { return new Response(null, { status: 404 }); }
    const range = parseRange(request.headers.get('range'), size);
    if (!range) return new Response(null, { status: 416, headers: { 'Content-Range': `bytes */${size}` } });
    const { start, end, partial } = range;
    const headers = { 'Content-Type': subtitle ? 'text/vtt; charset=utf-8' : item.mime,
      'Accept-Ranges': 'bytes', 'Content-Length': String(end - start + 1), 'Cache-Control': 'no-store' };
    if (partial) headers['Content-Range'] = `bytes ${start}-${end}/${size}`;
    const body = request.method === 'HEAD' ? null : Readable.toWeb(fs.createReadStream(file, { start, end }));
    return new Response(body, { status: partial ? 206 : 200, headers });
  }
}

module.exports = { OfflineLibrary, normalizeItem, parseRange, readJSON, writeJSON };
