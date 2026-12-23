'use strict';

const { spawn } = require('node:child_process');
const { createHash, createPublicKey, randomUUID } = require('node:crypto');
const fs = require('node:fs');
const fsp = require('node:fs/promises');
const path = require('node:path');
const { Readable, Transform } = require('node:stream');
const { pipeline } = require('node:stream/promises');
const { MAX_MANIFEST, VERSION, compareVersions, readSignedRelease } = require('./release-format');

const FEED = '/api/releases/windows';
const CHECK_INTERVAL = 30 * 60 * 1000;
const RETRY_INTERVAL = 5 * 60 * 1000;
const INSTALL_RETRY = 24 * 60 * 60 * 1000;
const INSTALL = `
$ErrorActionPreference = 'Stop'
$parent = Get-Process -Id $env:CINEVAULT_UPDATE_PROCESS -ErrorAction SilentlyContinue
if ($parent -and !$parent.WaitForExit(45000)) { exit 1 }
try {
  Start-Process -FilePath $env:CINEVAULT_UPDATE_INSTALLER -ArgumentList @('/S', '--updated', '--keep-shortcuts', '--currentuser') -WindowStyle Hidden -Wait
} finally {
  if (Test-Path -LiteralPath $env:CINEVAULT_UPDATE_APP -PathType Leaf) {
    Start-Process -FilePath $env:CINEVAULT_UPDATE_APP -ArgumentList '--updated' -WindowStyle Hidden
  }
}
`;

function isInstalled(executable) {
  return process.platform === 'win32' && !process.env.PORTABLE_EXECUTABLE_FILE
    && fs.existsSync(path.join(path.dirname(executable), 'Uninstall CineVault.exe'));
}

async function readLimited(response, limit) {
  const chunks = [];
  let size = 0;
  for await (const chunk of response.body) {
    size += chunk.length;
    if (size > limit) throw new Error('Manifeste trop volumineux');
    chunks.push(chunk);
  }
  return Buffer.concat(chunks);
}

async function matchesFile(file, entry, signal) {
  try {
    const info = await fsp.lstat(file);
    if (!info.isFile() || info.size !== entry.bytes) return false;
    const hash = createHash('sha256');
    for await (const chunk of fs.createReadStream(file, {signal})) hash.update(chunk);
    return hash.digest('hex') === entry.sha256;
  } catch (error) {
    if (error.code === 'ENOENT') return false;
    throw error;
  }
}

async function storeInstaller(response, file, entry, signal) {
  const length = response.headers.get('content-length');
  if (length !== null && length !== String(entry.bytes)) throw new Error('Taille de l’installateur inattendue');
  const hash = createHash('sha256');
  let bytes = 0;
  const meter = new Transform({transform(chunk, _encoding, done) {
    bytes += chunk.length;
    if (bytes > entry.bytes) return done(new Error('Installateur trop volumineux'));
    hash.update(chunk);
    done(null, chunk);
  }});
  const partial = path.join(path.dirname(file), randomUUID() + '.partial');
  try {
    await pipeline(Readable.fromWeb(response.body), meter, fs.createWriteStream(partial, {flags: 'wx'}), {signal});
    if (bytes !== entry.bytes || hash.digest('hex') !== entry.sha256) throw new Error('Installateur non authentifié');
    await fsp.rename(partial, file);
  } finally {
    await fsp.unlink(partial).catch(error => { if (error.code !== 'ENOENT') throw error; });
  }
}

function sameRelease(first, second) {
  return first.version === second.version && first.sha256 === second.sha256 && first.bytes === second.bytes;
}

function launchInstaller(file, executable) {
  const shell = path.join(process.env.SystemRoot, 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe');
  return new Promise((resolve, reject) => {
    const child = spawn(shell, ['-NoProfile', '-NonInteractive', '-EncodedCommand', Buffer.from(INSTALL, 'utf16le').toString('base64')], {
      detached: true, windowsHide: true, stdio: 'ignore',
      env: {...process.env, CINEVAULT_UPDATE_PROCESS: String(process.pid), CINEVAULT_UPDATE_INSTALLER: file, CINEVAULT_UPDATE_APP: executable}
    });
    child.once('error', reject);
    child.once('spawn', () => { child.unref(); resolve(() => child.kill()); });
  });
}

class WindowsUpdates {
  constructor(options) {
    Object.assign(this, options);
    this.publicKey = createPublicKey(fs.readFileSync(path.join(__dirname, 'release-public.pem')));
    this.manifestFile = path.join(this.folder, 'latest.json');
    this.attemptFile = path.join(this.folder, 'attempt.json');
    this.noticeFile = path.join(this.folder, 'notification.json');
    this.nextCheck = 0;
    this.nextDownload = 0;
    this.activityEpoch = 0;
    this.notice = null;
    this.noticeWrite = Promise.resolve();
    this.launchInstaller = options.launchInstaller || launchInstaller;
  }

  start() {
    const first = setTimeout(() => void this.run(), 15000);
    const interval = setInterval(() => void this.run(), 60000);
    first.unref();
    interval.unref();
  }

  suspendDownload() {
    this.activityEpoch++;
    this.download?.abort();
    if (this.release && this.notice?.phase !== 'installed' && !this.installing) {
      this.report(this.release, 'waiting-playback');
    }
  }

  noticeState() {
    if (!this.notice) return null;
    const { version, phase, createdAt, read } = this.notice;
    return { version, phase, createdAt, read };
  }

  saveNotice() {
    const data = JSON.stringify(this.notice);
    this.noticeWrite = this.noticeWrite.then(() => this.writeState(this.noticeFile, data))
      .catch(error => this.log('Enregistrement de la notification de mise à jour', error));
    return this.noticeWrite;
  }

  async markRead(version) {
    if (this.notice?.version === version && !this.notice.read) {
      this.notice.read = true;
      this.onChange?.(this.noticeState());
      await this.saveNotice();
    }
    return this.noticeState();
  }

  report(entry, phase) {
    if (compareVersions(entry.version, this.version) <= 0) return;
    const isNew = this.notice?.version !== entry.version;
    if (isNew) {
      this.notice = { version: entry.version, createdAt: Date.now(), read: false, phase };
      void this.saveNotice();
      this.announce?.(this.noticeState());
    } else {
      if (this.notice.phase === phase) return;
      this.notice.phase = phase;
    }
    this.onChange?.(this.noticeState());
  }

  async writeState(file, contents) {
    const partial = path.join(this.folder, randomUUID() + '.partial');
    try {
      await fsp.writeFile(partial, contents, {flag: 'wx'});
      await fsp.rename(partial, file);
    } finally {
      await fsp.unlink(partial).catch(error => { if (error.code !== 'ENOENT') throw error; });
    }
  }

  async prepare() {
    await fsp.mkdir(this.folder, {recursive: true});
    const folder = await fsp.lstat(this.folder);
    if (!folder.isDirectory() || folder.isSymbolicLink()) throw new Error('Dossier de mise à jour invalide');
    try {
      this.release = readSignedRelease(await fsp.readFile(this.manifestFile), this.publicKey, 'windows');
    } catch (error) {
      if (error.code !== 'ENOENT') this.log('Manifeste local invalide', error);
    }
    try { this.attempt = JSON.parse(await fsp.readFile(this.attemptFile, 'utf8')); }
    catch (error) { if (error.code !== 'ENOENT') this.log('Journal de mise à jour invalide', error); }
    try {
      const saved = JSON.parse(await fsp.readFile(this.noticeFile, 'utf8'));
      if (VERSION.test(saved?.version) && Number.isSafeInteger(saved.createdAt) &&
          saved.createdAt > 0 && saved.createdAt <= Date.now() && typeof saved.read === 'boolean') {
        const installed = saved.version === this.version;
        if (installed || saved.version === this.release?.version && compareVersions(saved.version, this.version) > 0) {
          this.notice = { version: saved.version, phase: installed ? 'installed' : 'available',
            createdAt: saved.createdAt, read: saved.read };
          this.onChange?.(this.noticeState());
        }
      }
    } catch (error) { if (error.code !== 'ENOENT') this.log('Notification de mise à jour illisible', error); }
    const files = await fsp.readdir(this.folder, {withFileTypes: true});
    await Promise.all(files.filter(file => file.isFile() && /^(?:[0-9a-f-]{36}\.partial|CineVault-Windows-Installation-\d+\.\d+\.\d+\.exe)$/.test(file.name)
      && (file.name !== this.release?.filename || compareVersions(this.release.version, this.version) <= 0))
      .map(file => fsp.unlink(path.join(this.folder, file.name))));
    this.ready = true;
  }

  request(url, signal) {
    return this.fetcher(url, {signal, redirect: 'error', credentials: 'omit', cache: 'no-store'});
  }

  async check(origin) {
    this.nextCheck = Date.now() + RETRY_INTERVAL;
    const response = await this.request(origin + FEED, AbortSignal.timeout(10000));
    if (response.status === 404) { this.nextCheck = Date.now() + CHECK_INTERVAL; return; }
    if (response.status !== 200) throw new Error('Manifeste inaccessible');
    const raw = await readLimited(response, MAX_MANIFEST);
    const entry = readSignedRelease(raw, this.publicKey, 'windows');
    if (this.release) {
      const order = compareVersions(entry.version, this.release.version);
      if (order < 0 || (order === 0 && !sameRelease(entry, this.release))) throw new Error('Retour de version rejeté');
    }
    this.nextCheck = Date.now() + CHECK_INTERVAL;
    if (this.release && sameRelease(entry, this.release)) return;
    await this.writeState(this.manifestFile, raw);
    const previous = this.release;
    this.release = entry;
    this.staged = null;
    if (previous) await fsp.unlink(path.join(this.folder, previous.filename)).catch(error => { if (error.code !== 'ENOENT') throw error; });
  }

  async stage(origin, file, entry) {
    if (this.staged === entry) return true;
    if (Date.now() < this.nextDownload) return false;
    const controller = new AbortController();
    this.download = controller;
    this.nextDownload = Date.now() + RETRY_INTERVAL;
    const signal = AbortSignal.any([controller.signal, AbortSignal.timeout(20 * 60 * 1000)]);
    try {
      if (!await matchesFile(file, entry, signal)) {
        if (!origin) return false;
        this.report(entry, 'downloading');
        const response = await this.request(origin + FEED + '/files/' + entry.filename, signal);
        if (response.status !== 200 || !response.body) throw new Error('Installateur inaccessible');
        await storeInstaller(response, file, entry, signal);
      }
      this.staged = entry;
      return true;
    } catch (error) {
      if (controller.signal.aborted) {
        this.nextDownload = 0;
        return false;
      }
      this.nextCheck = 0;
      throw error;
    } finally { this.download = null; }
  }

  async run() {
    if (this.running || this.installing || !VERSION.test(this.version)) return;
    this.running = true;
    try {
      if (!this.ready) await this.prepare();
      const origin = this.origin();
      if (origin && Date.now() >= this.nextCheck) {
        try { await this.check(origin); }
        catch (error) { this.log('Vérification de la mise à jour', error); }
      }
      const entry = this.release;
      if (!entry || compareVersions(entry.version, this.version) <= 0) return;
      if (this.notice?.version !== entry.version) this.report(entry, 'available');
      if (await this.busy()) {
        this.report(entry, 'waiting-playback');
        return;
      }
      const file = path.join(this.folder, entry.filename);
      if (!await this.stage(origin, file, entry)) return;
      if (!this.idle()) {
        this.report(entry, 'waiting-idle');
        return;
      }
      this.report(entry, 'ready');
      if (this.attempt?.sha256 === entry.sha256 && Date.now() - this.attempt.time < INSTALL_RETRY) return;
      const epoch = this.activityEpoch;
      if (!await matchesFile(file, entry)) {
        this.staged = null;
        return;
      }
      const stillIdle = async () => this.idle() && !await this.busy()
        && this.idle() && this.activityEpoch === epoch;
      if (!await stillIdle()) return;
      const attempt = {sha256: entry.sha256, time: Date.now()};
      await this.writeState(this.attemptFile, JSON.stringify(attempt));
      let cancel;
      try {
        if (!await stillIdle()) return;
        cancel = await this.launchInstaller(file, this.executable);
        if (!await stillIdle()) return;
        this.attempt = attempt;
        this.installing = true;
        this.report(entry, 'installing');
        this.quit();
        cancel = null;
      } finally {
        if (!this.installing) {
          cancel?.();
          await fsp.unlink(this.attemptFile).catch(error => { if (error.code !== 'ENOENT') throw error; });
        }
      }
    } catch (error) {
      this.installing = false;
      this.log('Mise à jour de CinéVault', error);
    } finally { this.running = false; }
  }
}

module.exports = { isInstalled, WindowsUpdates, matchesFile, storeInstaller };
