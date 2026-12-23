'use strict';
const fs = require('node:fs');
const path = require('node:path');
const net = require('node:net');

const INVITATION_CODES = Object.freeze({
  list: /^[A-Za-z0-9_-]{1,64}$/,
  room: /^[A-Za-z0-9]{8}$/,
  jam: /^[A-Za-z0-9]{6}$/,
});

function parseInvitation(value) {
  if (typeof value !== 'string' || value.length > 2048 || /[\s\\"]/.test(value)) return null;
  try {
    const url = new URL(value);
    if (url.protocol !== 'cinevault:' || url.username || url.password || url.hash || url.searchParams.getAll('server').length > 1) return null;
    const film = url.host === 'film';
    const kind = film ? 'film' : url.pathname.slice(1);
    if (!film && (url.host !== 'invite' || !Object.hasOwn(INVITATION_CODES, kind))) return null;
    if ([...url.searchParams.keys()].some(key => key !== 'server' && (film || key !== 'code'))) return null;

    let code = url.pathname.slice(1);
    if (film) {
      if (!/^(?:[1-9][0-9]{0,9}|p[0-9a-f]{32})$/.test(code)) return null;
    } else {
      if (url.searchParams.getAll('code').length !== 1) return null;
      const rawCode = url.searchParams.get('code');
      if (rawCode.trim() !== rawCode || !INVITATION_CODES[kind].test(rawCode)) return null;
      code = kind === 'list' ? rawCode : rawCode.toUpperCase();
    }
    let server = '';
    if (url.searchParams.has('server')) {
      const address = url.searchParams.get('server');
      if (!/^https?:\/\/[^\s\\]+$/i.test(address) || address.trim() !== address) return null;
      const origin = new URL(address);
      if (!['http:', 'https:'].includes(origin.protocol) || origin.username || origin.password || origin.pathname !== '/' || origin.search || origin.hash) return null;
      server = origin.origin;
    }
    return { kind, code, server };
  } catch { return null; }
}

function invitationFromArgv(argv) {
  const delimiter = argv.indexOf('--');
  if (delimiter >= 0) return argv.length === delimiter + 2 ? parseInvitation(argv[delimiter + 1]) : null;
  return argv.slice(1).map(parseInvitation).find(Boolean) || null;
}

function ensureWindowsInvitationProtocol(app, executable, portableExecutable, isFile = filename => fs.statSync(filename, { throwIfNoEntry: false })?.isFile()) {
  if (app.getApplicationNameForProtocol('cinevault://film/1')) return true;
  const target = portableExecutable || executable;
  if (!path.win32.isAbsolute(target) || path.win32.extname(target).toLowerCase() !== '.exe' || !isFile(target)) return false;
  return app.setAsDefaultProtocolClient('cinevault', target, ['--']);
}

function sameServerAddress(address, other) {
  try {
    const first = new URL(address), second = new URL(other);
    return first.origin === second.origin ||
      (first.protocol === 'http:' && second.protocol === 'https:' && first.hostname === second.hostname);
  } catch { return false; }
}

function invitationTarget(base, invitation) {
  const target = new URL(base + '/');
  if (invitation.kind === 'jam') target.hash = new URLSearchParams({ jam: invitation.code });
  else {
    const name = { list: 'cvList', room: 'cvRoom', film: 'cvFilm' }[invitation.kind];
    target.searchParams.set(name, invitation.code);
  }
  return target.href;
}

function normalizeAddress(input, { optional = false } = {}) {
  const raw = String(input ?? '').trim();
  if (!raw && optional) return '';
  if (!raw) throw new Error('Indique l’adresse publique ou le domaine de ton serveur.');
  if (raw.length > 2048 || /[\s\\]/.test(raw)) throw new Error('Cette adresse contient des caractères invalides.');
  const hasScheme = /^[a-z][a-z0-9+.-]*:\/\//i.test(raw);
  let url;
  try { url = new URL(hasScheme ? raw : 'http://' + raw); }
  catch (_) { throw new Error('Adresse invalide. Exemple : 198.51.100.45:5174 ou https://mon-serveur.fr'); }
  if (!['http:', 'https:'].includes(url.protocol) || !url.hostname || url.username || url.password || url.search || url.hash) {
    throw new Error('Utilise une adresse HTTP ou HTTPS sans mot de passe ni paramètres.');
  }
  if (!hasScheme && !url.port) url.port = '5174';
  return url.href.replace(/\/+$/, '');
}

function validateSettings(settings) {
  if (!settings || typeof settings !== 'object') throw new Error('Configuration invalide.');
  return {
    publicUrl: normalizeAddress(settings.publicUrl),
    localUrl: normalizeAddress(settings.localUrl, { optional: true })
  };
}

function readSettings(filename, defaults) {
  try { return validateSettings(JSON.parse(fs.readFileSync(filename, 'utf8'))); }
  catch (_) { return validateSettings(defaults); }
}

function saveSettings(filename, settings) {
  const value = validateSettings(settings);
  fs.mkdirSync(path.dirname(filename), { recursive: true });
  const temp = filename + '.tmp';
  fs.writeFileSync(temp, JSON.stringify(value, null, 2), { encoding: 'utf8', mode: 0o600 });
  fs.renameSync(temp, filename);
  return value;
}

function isPublicIp(host) {
  if (net.isIP(host) !== 4) return false;
  const [a, b] = host.split('.').map(Number);
  return !(a === 0 || a === 10 || a === 127 || a >= 224 ||
    (a === 169 && b === 254) || (a === 172 && b >= 16 && b <= 31) ||
    (a === 192 && b === 168) || (a === 100 && b >= 64 && b <= 127));
}

function learnPublicAddress(settings, report) {
  try {
    const current = new URL(settings.publicUrl);
    // A user-supplied domain is stable and must not be replaced by an IP address.
    if (!net.isIP(current.hostname.replace(/^\[|\]$/g, ''))) return settings;
    if (!report || !report.ok || !isPublicIp(report.public_ip)) return settings;
    const port = Number(report.port);
    if (!Number.isInteger(port) || port < 1 || port > 65535) return settings;
    const scheme = current.protocol === 'https:' ? 'https' : 'http';
    const publicUrl = normalizeAddress(`${scheme}://${report.public_ip}:${port}`);
    return publicUrl === settings.publicUrl ? settings : { ...settings, publicUrl };
  } catch (_) { return settings; }
}

async function readLimited(response, limit = 262144) {
  if (!response.body) return '';
  const reader = response.body.getReader();
  const parts = []; let size = 0;
  try {
    while (size < limit) {
      const { done, value } = await reader.read();
      if (done) break;
      const chunk = value.slice(0, limit - size);
      parts.push(Buffer.from(chunk)); size += chunk.length;
    }
  } finally { await reader.cancel().catch(() => {}); }
  return Buffer.concat(parts).toString('utf8');
}

async function probeAddress(base, fetcher = fetch, timeoutMs = 3500) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  let url = normalizeAddress(base);
  const initial = new URL(url);
  try {
    for (let redirects = 0; redirects < 4; redirects++) {
      const response = await fetcher(url + '/', { signal: controller.signal, redirect: 'manual', credentials: 'omit' });
      if ([301, 302, 303, 307, 308].includes(response.status)) {
        const target = new URL(response.headers.get('location') || '', url + '/');
        const safeUpgrade = initial.protocol === 'http:' && target.protocol === 'https:' && target.hostname === initial.hostname;
        if (target.origin !== initial.origin && !safeUpgrade) throw new Error('Le serveur redirige vers une autre adresse. Indique directement son adresse finale.');
        url = normalizeAddress(target.href);
        continue;
      }
      if (!response.ok) throw new Error(`Le serveur répond avec une erreur (${response.status}).`);
      const html = (await readLimited(response)).normalize('NFD').replace(/[\u0300-\u036f]/g, '');
      if (!/<title[^>]*>[^<]*CineVault/i.test(html) || !/(views-wrap|\/static\/js\/app\.js)/i.test(html)) {
        throw new Error('Cette adresse répond, mais ce n’est pas le site CinéVault.');
      }
      return { ok: true, url };
    }
    throw new Error('Le serveur redirige trop de fois.');
  } catch (error) {
    return { ok: false, url: base, error: controller.signal.aborted ? 'Le serveur n’a pas répondu à temps.' : (error.message || 'Connexion impossible.') };
  } finally { clearTimeout(timer); }
}

async function findServer(settings, fetcher = fetch, { timeouts = [2500, 6500] } = {}) {
  const candidates = [...new Set([settings.localUrl, settings.publicUrl].filter(Boolean))];
  let failures = [];
  for (const timeout of timeouts) {
    const results = candidates.map(url => probeAddress(url, fetcher, timeout));
    try {
      return await Promise.any(results.map(async promise => {
        const result = await promise;
        if (!result.ok) throw result;
        return result;
      }));
    } catch (error) { failures = error.errors || []; }
  }
  return { ok: false, failures, error: 'Serveur introuvable. Vérifie ou remplace l’adresse de la maison ci-dessous.' };
}

const OFFICIAL_TV = Object.freeze({
  telequebec: 'https://players.brightcove.net/6150020952001/R35LpOeJ4_default/index.html?videoId=6391088380112',
  lcp: 'https://geo.dailymotion.com/player/xysxo.html?video=xgepjr&autoPlay=1'
});
function officialTvTarget(id) {
  if (typeof id !== 'string' || !Object.hasOwn(OFFICIAL_TV, id)) throw new Error('Chaîne officielle inconnue.');
  return OFFICIAL_TV[id];
}
function officialTvArgs(id) { return ['--new-window', '--app=' + officialTvTarget(id)]; }

module.exports = { normalizeAddress, validateSettings, readSettings, saveSettings, learnPublicAddress, probeAddress, findServer, isPublicIp, officialTvTarget, officialTvArgs, parseInvitation, invitationFromArgv, ensureWindowsInvitationProtocol, sameServerAddress, invitationTarget };
