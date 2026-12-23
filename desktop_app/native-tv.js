'use strict';
const path = require('node:path');
const fs = require('node:fs');
const crypto = require('node:crypto');
const {spawn} = require('node:child_process');

function validRect(rect, window, zoom = 1) {
  if (!rect || !['x', 'y', 'width', 'height'].every(key => Number.isFinite(rect[key])) ||
      rect.width < 0 || rect.height < 0 || !Number.isFinite(zoom) || zoom <= 0) throw new Error('invalid_bounds');
  const [width, height] = window.getContentSize();
  if (![width, height].every(value => Number.isFinite(value) && value >= 0)) throw new Error('invalid_bounds');
  const edge = (value, limit) => Math.max(0, Math.min(limit, Math.round(value * zoom)));
  const x = edge(rect.x, width), y = edge(rect.y, height);
  const right = edge(rect.x + rect.width, width), bottom = edge(rect.y + rect.height, height);
  return {x, y, width: Math.max(0, right - x), height: Math.max(0, bottom - y)};
}

// selfTest is an internal test harness option, never supplied through renderer IPC.
function create({window, folder, userData, onStart = () => {}, onStatus = () => {}, spawnHost = spawn, selfTest = false}) {
  const registry = JSON.parse(fs.readFileSync(path.join(folder, 'channels.json'), 'utf8'));
  let active = null, serial = 0, closed = false;

  function retire(owner, reason = 'player_closed') {
    if (!owner || owner.stopped) return;
    owner.stopped = true;
    if (active === owner) active = null;
    clearTimeout(owner.startTimer);
    if (!owner.settled) { owner.settled = true; owner.rejectReady(new Error(reason)); }
    owner.pending.forEach(entry => { clearTimeout(entry.timer); entry.reject(new Error(reason)); });
    owner.pending.clear();
    try { owner.child.stdin.end('{"cmd":"close"}\n'); } catch {}
    const timer = setTimeout(() => { try { if (owner.child.exitCode == null) owner.child.kill(); } catch {} }, 2000);
    timer.unref();
    owner.child.once('exit', () => clearTimeout(timer));
  }
  function stop() { retire(active); }

  function send(command, owner = active) {
    if (!owner || owner !== active || owner.stopped || owner.child.exitCode != null) return Promise.reject(new Error('player_closed'));
    const requestId = ++serial;
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        owner.pending.delete(requestId);
        reject(new Error('player_timeout'));
      }, 15000);
      timer.unref();
      const fail = error => {
        if (!owner.pending.has(requestId)) return;
        clearTimeout(timer); owner.pending.delete(requestId); reject(error);
      };
      owner.pending.set(requestId, {resolve, reject, timer});
      try { owner.child.stdin.write(JSON.stringify({...command, requestId}) + '\n', error => { if (error) fail(error); }); }
      catch (error) { fail(error); }
    });
  }

  function start(account) {
    if (closed) return Promise.reject(new Error('player_closed'));
    if (typeof account !== 'string' || !account || account.length > 8192) return Promise.reject(new Error('authentication_required'));
    const key = crypto.createHash('sha256').update(account).digest('hex');
    if (active && active.key === key) return active.ready;
    stop();
    const profile = path.join(userData, 'tv-profiles', key);
    let child;
    try {
      const args = [window.getNativeWindowHandle().readBigUInt64LE().toString(), profile];
      if (selfTest === true) args.push('--self-test');
      child = spawnHost(path.join(folder, 'CineVaultTvHost.exe'), args, {windowsHide: true, stdio: ['pipe', 'pipe', 'pipe']});
    } catch { return Promise.reject(new Error('webview_unavailable')); }
    const owner = {child, key, pending: new Map(), settled: false, stopped: false, buffer: ''};
    owner.ready = new Promise((resolve, reject) => { owner.resolveReady = resolve; owner.rejectReady = reject; });
    active = owner;
    owner.startTimer = setTimeout(() => { retire(owner, 'webview_unavailable'); }, 20000);
    owner.startTimer.unref();
    child.once('error', () => retire(owner, owner.settled ? 'player_closed' : 'webview_unavailable'));
    child.once('exit', () => retire(owner, owner.settled ? 'player_closed' : 'webview_unavailable'));
    child.stdin.on('error', () => retire(owner, owner.settled ? 'player_closed' : 'webview_unavailable'));
    child.stderr.on('data', () => {});
    // An exited helper's late output must never stop or resolve requests for its replacement.
    child.stdout.setEncoding('utf8');
    child.stdout.on('data', chunk => {
      if (owner !== active || owner.stopped) return;
      owner.buffer += chunk;
      if (owner.buffer.length > 65536) { retire(owner, 'player_protocol_error'); return; }
      let newline;
      while ((newline = owner.buffer.indexOf('\n')) >= 0) {
        const line = owner.buffer.slice(0, newline).replace(/^\uFEFF/, '');
        owner.buffer = owner.buffer.slice(newline + 1);
        let message; try { message = JSON.parse(line); } catch { continue; }
        if (!message || typeof message !== 'object' || Array.isArray(message)) continue;
        if (message.type === 'ready' && !owner.settled) {
          owner.settled = true; clearTimeout(owner.startTimer); owner.resolveReady(owner);
        } else if (message.type === 'error' && !owner.settled) {
          retire(owner, 'webview_unavailable'); return;
        }
        const entry = owner.pending.get(message.requestId);
        if (entry) {
          owner.pending.delete(message.requestId); clearTimeout(entry.timer);
          if (message.ok) entry.resolve(message); else entry.reject(new Error(message.error || 'player_error'));
        } else if (['navigation', 'error', 'fullscreen', 'close_requested'].includes(message.type)) {
          onStatus({type: message.type, ok: message.ok === true, active: message.active === true, code: message.code || message.error || ''});
        }
      }
    });
    return owner.ready;
  }

  const api = {
    canOpen: id => typeof id === 'string' && Object.hasOwn(registry, id),
    isActive: () => !!active,
    async open(id, rect, account) {
      if (typeof id !== 'string' || !Object.hasOwn(registry, id)) throw new Error('unknown_channel');
      onStart();
      const bounds = validRect(rect, window, window.webContents.getZoomFactor());
      const owner = await start(account);
      return send({cmd: 'open', id, rect: bounds}, owner);
    },
    resize: rect => active ? send({cmd: 'rect', rect: validRect(rect, window, window.webContents.getZoomFactor())}) : Promise.resolve({ok: true}),
    stop,
    destroy() { closed = true; stop(); },
  };
  if (selfTest === true) api.diagnostic = ({play = false} = {}) => send({cmd: 'diagnostic', play: play === true});
  return api;
}
module.exports = {create, validRect};
