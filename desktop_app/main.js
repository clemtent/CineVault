'use strict';
const { app, BrowserWindow, Menu, Notification, protocol, session, net, ipcMain, shell, dialog, powerSaveBlocker, powerMonitor, screen, nativeTheme } = require('electron');
const fs = require('node:fs');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const core = require('./core');
const { OfflineLibrary, readJSON, writeJSON } = require('./offline');
const { describeBounds, restoreBounds } = require('./pip-bounds');
const { isInstalled, WindowsUpdates } = require('./updates');
const { DualScreen } = require('./dual-screen');
const defaults = require('./defaults.json');
const i18n = require('./ui/i18n');
// Menus et boîtes de dialogue : français si Windows est en français, anglais sinon.
const t = text => i18n.translate(text, app.getLocale());
const UI_URL = 'cinevault://app/index.html';
const OFFLINE_URL = 'cinevault://app/offline.html';
const ROOT = __dirname;
const APPEARANCE_MODES = new Set(['default', 'dark', 'light', 'console']);
const APP_ID = 'ca.cinevault.desktop';
const UPDATE_TOAST_CLID = '{ED5C84E0-2289-4DBF-9411-CF4A1CB26D65}';
const UPDATE_TOAST_ARGUMENT = 'cinevault-update-notice';
const separator = process.argv.indexOf('--');
const APP_ARGS = separator === -1 ? process.argv : process.argv.slice(0, separator);
const SELF_TEST = APP_ARGS.includes('--self-test');
const STARTUP_CHECK = APP_ARGS.includes('--startup-check');
const REGISTER_LINKS_ONLY = APP_ARGS.includes('--register-links-only');
const registeredSessions = new WeakSet();
const musicPipWindows = new Set();
const playingContents = new Set();
let updates, updateToast, pendingUpdateOpen = false;
let nativeTv, nativeTvRequest = 0;
let mainWindow, settingsWindow, settings, configFile, activeUrl = '', busy = false, stateError = '', sleepBlocker;
let offline, offlineWindow, offlineIdentity, offlineEpoch = 0, pipFile;
let storageDialogOpen = false;
let appearanceMode = 'default', appearanceFile, appearanceConfigured = false, lastAppearance;
let theater, quitting = false;
let pendingInvitation = core.invitationFromArgv(process.argv), approvedInvitation, readyForInvitations = false;
let invitedServer = false;

protocol.registerSchemesAsPrivileged([{ scheme: 'cinevault', privileges: { standard: true, secure: true, supportFetchAPI: true, stream: true } }]);
app.setName('CinéVault');
app.setAppUserModelId(APP_ID);
if (process.platform === 'win32') app.setToastActivatorCLSID(UPDATE_TOAST_CLID);
if (SELF_TEST || STARTUP_CHECK) {
  const index = APP_ARGS.indexOf(STARTUP_CHECK ? '--startup-check-output' : '--self-test-output');
  const output = index >= 0 ? APP_ARGS[index + 1] : path.join(process.cwd(), 'desktop-self-test.json');
  app.setPath('userData', path.join(path.dirname(path.resolve(output)), STARTUP_CHECK ? 'desktop-startup-test-profile' : 'desktop-test-profile'));
}

function logFailure(label, error) {
  try {
    const folder = app.getPath('userData'); fs.mkdirSync(folder, { recursive: true });
    fs.appendFileSync(path.join(folder, 'startup.log'), `[${new Date().toISOString()}] ${label}\n${error?.stack || error}\n`);
  } catch (_) {}
}

app.on('web-contents-created', (_event, contents) => {
  contents.on('media-started-playing', () => {
    playingContents.add(contents);
    updates?.suspendDownload();
  });
  contents.on('media-paused', () => playingContents.delete(contents));
  contents.on('render-process-gone', () => playingContents.delete(contents));
  contents.on('destroyed', () => playingContents.delete(contents));
});

async function windowIsPlaying(window) {
  const contents = window.webContents;
  if (contents.isCurrentlyAudible()) return true;
  let timer;
  try {
    return await Promise.race([
      contents.executeJavaScript(`Boolean(document.pictureInPictureElement) ||
        Array.from(document.querySelectorAll('video, audio')).some(media => !media.paused && !media.ended)`),
      new Promise(resolve => { timer = setTimeout(() => resolve(true), 1500); timer.unref(); })
    ]);
  } catch { return !window.isDestroyed(); }
  finally { clearTimeout(timer); }
}

async function updateBusy() {
  if (busy || pendingInvitation || theater?.active || nativeTv?.isActive() || offline?.active ||
      offline?.moving || storageDialogOpen || playingContents.size) return true;
  const windows = BrowserWindow.getAllWindows().filter(window => !window.isDestroyed());
  return (await Promise.all(windows.map(windowIsPlaying))).some(Boolean);
}

function startUpdates() {
  if (!app.isPackaged || !isInstalled(process.execPath)) return;
  try {
    configureUpdateShortcut();
    updates = new WindowsUpdates({
      folder: path.join(app.getPath('userData'), 'updates'), version: app.getVersion(), executable: process.execPath,
      fetcher: (url, options) => net.fetch(url, options),
      origin: () => activeUrl && !invitedServer && !busy ? new URL(activeUrl).origin : '',
      busy: updateBusy, idle: () => powerMonitor.getSystemIdleTime() >= 300,
      quit: () => app.quit(), log: logFailure,
      onChange: notice => {
        for (const window of [mainWindow, theater?.companion]) sendTheaterEvent(window, 'cv:updates-state', notice);
      },
      announce: notifyWindowsUpdate
    });
    updates.start();
  } catch (error) { logFailure('Initialisation des mises à jour', error); }
}

function configureUpdateShortcut() {
  try {
    if (!process.env.APPDATA) return;
    const programs = path.join(process.env.APPDATA, 'Microsoft', 'Windows', 'Start Menu', 'Programs');
    const shortcut = path.join(programs, 'CinéVault.lnk');
    if (!fs.existsSync(shortcut)) return;
    const details = shell.readShortcutLink(shortcut);
    if (path.resolve(details.target).toLowerCase() !== path.resolve(process.execPath).toLowerCase()) return;
    if (details.appUserModelId === APP_ID && details.toastActivatorClsid?.toUpperCase() === UPDATE_TOAST_CLID) return;
    if (!shell.writeShortcutLink(shortcut, 'update', {
      target: details.target, appUserModelId: APP_ID, toastActivatorClsid: UPDATE_TOAST_CLID
    })) throw new Error('Impossible d’identifier le raccourci dans le centre de notifications.');
  } catch (error) { logFailure('Raccourci des notifications Windows', error); }
}

function openUpdateNotifications() {
  pendingUpdateOpen = true;
  const window = theater?.companion || mainWindow;
  if (!window || window.isDestroyed()) return;
  if (window.isMinimized()) window.restore();
  window.show();
  window.focus();
  if (sendTheaterEvent(window, 'cv:updates-open')) pendingUpdateOpen = false;
}

function notifyWindowsUpdate(notice) {
  try {
    if (!Notification.isSupported()) return;
    updateToast?.close();
    const toast = new Notification({
      toastXml: `<toast launch="${UPDATE_TOAST_ARGUMENT}"><visual><binding template="ToastGeneric">
        <text>CinéVault ${notice.version} est disponible</text>
        <text>L’installation automatique attend la fin de tes lectures et cinq minutes d’inactivité.</text>
        </binding></visual><audio silent="true"/></toast>`
    });
    updateToast = toast;
    const expiry = setTimeout(() => { if (updateToast === toast) updateToast = null; }, 60000);
    expiry.unref();
    const release = () => { clearTimeout(expiry); if (updateToast === toast) updateToast = null; };
    toast.once('click', release);
    toast.once('close', release);
    toast.once('failed', (_event, error) => { release(); logFailure('Notification Windows de mise à jour', error); });
    toast.show();
  } catch (error) { logFailure('Notification Windows de mise à jour', error); }
}

function appearanceState() {
  return { mode: appearanceMode, scheme: nativeTheme.shouldUseDarkColors ? 'dark' : 'light', configured: appearanceConfigured };
}

function appearanceBackground(state = appearanceState()) {
  if (state.scheme === 'light') return '#f3f3f4';
  return state.mode === 'console' ? '#15161a' : '#101113';
}

function broadcastAppearance() {
  const state = appearanceState();
  if (lastAppearance?.mode === state.mode && lastAppearance.scheme === state.scheme && lastAppearance.configured === state.configured) return;
  lastAppearance = state;
  const trustedWindows = [
    [mainWindow, url => url === UI_URL || onTheaterOrigin(url)],
    [settingsWindow, url => url === UI_URL],
    [offlineWindow, url => url === OFFLINE_URL],
    [theater?.companion, onTheaterOrigin]
  ];
  for (const [window, isTrusted] of trustedWindows) {
    if (!window || window.isDestroyed() || !isTrusted(window.webContents.getURL())) continue;
    window.setBackgroundColor(appearanceBackground(state));
    window.webContents.send('cv:appearance-changed', state);
  }
}

function applyAppearance(mode) {
  appearanceMode = mode;
  nativeTheme.themeSource = mode === 'default' ? 'system' : mode === 'console' ? 'dark' : mode;
  broadcastAppearance();
  return appearanceState();
}

function initializeAppearance() {
  appearanceFile = path.join(app.getPath('userData'), 'appearance.json');
  const mode = readJSON(appearanceFile, null)?.mode;
  appearanceConfigured = APPEARANCE_MODES.has(mode);
  applyAppearance(appearanceConfigured ? mode : 'default');
  nativeTheme.on('updated', broadcastAppearance);
}

function isAppearanceWindow(event) {
  return !!event.senderFrame && event.senderFrame === event.sender.mainFrame
    && (isLocal(event) || isOffline(event) || isRemote(event) || isTheaterCompanion(event));
}

function registerLocalProtocol(targetSession, offlineOnly = false) {
  if (registeredSessions.has(targetSession)) return;
  targetSession.protocol.handle('cinevault', request => {
    const url = new URL(request.url);
    const files = { '/index.html': 'ui/index.html', '/renderer.js': 'ui/renderer.js', '/styles.css': 'ui/styles.css',
      '/appearance.css': 'ui/appearance.css', '/appearance.js': 'ui/appearance.js', '/i18n.js': 'ui/i18n.js',
      '/assets/cinevault-mark.png': 'assets/cinevault-mark.png', '/assets/cinevault-logo.png': 'assets/cinevault-logo.png' };
    if (url.hostname !== 'app') return new Response(null, { status: 404 });
    if (offlineOnly) {
      if (url.pathname.startsWith('/media/')) return offline.file(request, url.pathname);
      Object.assign(files, { '/offline.html': 'ui/offline.html', '/offline.js': 'ui/offline.js', '/offline.css': 'ui/offline.css' });
    }
    const relative = files[url.pathname];
    return relative ? net.fetch(pathToFileURL(path.join(ROOT, relative)).href) : new Response('Not found', { status: 404 });
  });
  registeredSessions.add(targetSession);
}

function createMainWindow({ show = true } = {}) {
  // The persistent profile has its own protocol registry, independent of defaultSession.
  registerLocalProtocol(session.fromPartition('persist:cinevault'));
  const window = new BrowserWindow({
    show, width: 1440, height: 900, minWidth: 620, minHeight: 520, title: 'CinéVault',
    backgroundColor: appearanceBackground(), icon: path.join(ROOT, 'assets/cinevault.ico'), autoHideMenuBar: true,
    webPreferences: { preload: path.join(ROOT, 'preload.js'), partition: 'persist:cinevault',
      nodeIntegration: false, contextIsolation: true, sandbox: true, autoplayPolicy: 'no-user-gesture-required' }
  });
  installWindowBehavior(window);
  window.on('close', event => {
    if (!quitting && theater?.active && mainWindow === window) {
      event.preventDefault();
      theater.close();
    }
  });
  window.on('closed', () => {
    if (mainWindow !== window) return;
    theater?.close({ restore: false, focus: false });
    mainWindow = null;
  });
  return window;
}

function theaterOrigin() {
  if (!activeUrl) return '';
  try { return new URL(activeUrl).origin; } catch (_) { return ''; }
}

function onTheaterOrigin(url) {
  const origin = theaterOrigin();
  if (!origin) return false;
  try { return new URL(url).origin === origin; } catch (_) { return false; }
}

function createTheaterCompanion(bounds) {
  const window = new BrowserWindow({
    ...bounds, show: false, minWidth: 510, minHeight: 430, title: t('CinéVault · Commandes'),
    backgroundColor: appearanceBackground(), icon: path.join(ROOT, 'assets/cinevault.ico'), autoHideMenuBar: true,
    webPreferences: {
      preload: path.join(ROOT, 'preload.js'), partition: 'persist:cinevault',
      nodeIntegration: false, contextIsolation: true, sandbox: true,
      additionalArguments: ['--cv-theater-companion']
    }
  });
  const contents = window.webContents;
  contents.setAudioMuted(true);
  contents.setWindowOpenHandler(details => {
    if (safeExternal(details.url)) shell.openExternal(details.url).catch(() => {});
    return { action: 'deny' };
  });
  contents.on('will-navigate', (event, url) => {
    if (onTheaterOrigin(url)) return;
    event.preventDefault();
    if (safeExternal(url)) shell.openExternal(url).catch(() => {});
  });
  contents.on('will-redirect', (event, url) => {
    if (!onTheaterOrigin(url)) event.preventDefault();
  });
  contents.on('did-finish-load', () => theater?.notifyDisplays());
  return window;
}

function sendTheaterEvent(window, channel, ...args) {
  if (!window || window.isDestroyed() || !onTheaterOrigin(window.webContents.getURL())) return false;
  window.webContents.send(channel, ...args);
  return true;
}

function state() { return { settings, busy, error: stateError, activeUrl, version: app.getVersion() }; }
function isLocal(event) {
  return [mainWindow, settingsWindow].some(w => w && !w.isDestroyed() && w.webContents === event.sender)
    && event.senderFrame === event.sender.mainFrame && event.senderFrame.url === UI_URL;
}
function isRemote(event) {
  try {
    return mainWindow && !mainWindow.isDestroyed() && event.sender === mainWindow.webContents
      && event.senderFrame === event.sender.mainFrame && !!activeUrl
      && new URL(event.senderFrame.url).origin === new URL(activeUrl).origin;
  } catch (_) { return false; }
}

function isTheaterCompanion(event) {
  try {
    const window = theater?.companion;
    return window && !window.isDestroyed() && event.sender === window.webContents &&
      event.senderFrame === event.sender.mainFrame && onTheaterOrigin(event.senderFrame.url);
  } catch (_) { return false; }
}

function isOffline(event) {
  return offlineWindow && !offlineWindow.isDestroyed() && event.sender === offlineWindow.webContents
    && event.senderFrame === event.sender.mainFrame && event.senderFrame.url === OFFLINE_URL;
}

function refreshOfflineView() {
  if (offlineWindow && !offlineWindow.isDestroyed()) offlineWindow.webContents.send('cv:offline-state', offline.view());
}

async function openOffline() {
  if (offlineWindow && !offlineWindow.isDestroyed()) { refreshOfflineView(); offlineWindow.show(); offlineWindow.focus(); return; }
  const offlineSession = session.fromPartition('cinevault-offline');
  registerLocalProtocol(offlineSession, true);
  offlineSession.setPermissionRequestHandler((_contents, _permission, callback) => callback(false));
  offlineWindow = new BrowserWindow({ width: 950, height: 730, minWidth: 510, minHeight: 470,
    parent: mainWindow, title: t('CinéVault · Hors ligne'), autoHideMenuBar: true,
    show: !SELF_TEST,
    backgroundColor: appearanceBackground(), icon: path.join(ROOT, 'assets/cinevault.ico'),
    webPreferences: { preload: path.join(ROOT, 'preload.js'), session: offlineSession,
      nodeIntegration: false, contextIsolation: true, sandbox: true } });
  offlineWindow.removeMenu();
  offlineWindow.webContents.setBackgroundThrottling(false);
  offlineWindow.on('closed', () => { offlineWindow = null; });
  offlineWindow.webContents.setWindowOpenHandler(() => ({ action: 'deny' }));
  offlineWindow.webContents.on('will-navigate', event => event.preventDefault());
  await offlineWindow.loadURL(OFFLINE_URL);
}

function forgetOffline() {
  ++offlineEpoch;
  offlineIdentity = null;
  offlineWindow?.close();
  offline.forget();
}

function disconnectOffline() {
  ++offlineEpoch;
  offlineIdentity = null;
  offline.disconnect();
  refreshOfflineView();
}

async function authorizeOffline({ force = false } = {}) {
  if (!activeUrl || !mainWindow || mainWindow.isDestroyed()) return false;
  const base = new URL(activeUrl).origin;
  if (new URL(mainWindow.webContents.getURL()).origin !== base) return false;
  const epoch = offlineEpoch;
  const token = await mainWindow.webContents.executeJavaScript("localStorage.getItem('cv_token') || ''");
  if (epoch !== offlineEpoch || typeof token !== 'string' || !token || token.length > 8192) return false;
  if (!force && offlineIdentity?.base === base && offlineIdentity.token === token && Date.now() - offlineIdentity.at < 30000) return true;
  let result, identity;
  try {
    result = await net.fetch(`${base}/api/auth/me`, { redirect: 'error',
      headers: { 'X-Auth-Token': token }, signal: AbortSignal.timeout(6000) });
    identity = await result.json();
  } catch {
    if (epoch === offlineEpoch) disconnectOffline();
    return false;
  }
  if (epoch !== offlineEpoch || new URL(mainWindow.webContents.getURL()).origin !== base) return false;
  if (result.status === 401) { forgetOffline(); return false; }
  if (!result.ok || !identity?.ok || !identity.user?.id) return false;
  const serverId = typeof identity.offline_server_id === 'string' ? identity.offline_server_id.slice(0, 160) : '';
  const oldKey = offline.selection?.key;
  offline.setSession(base, token, identity.user, serverId);
  if (oldKey && oldKey !== offline.selection.key) offlineWindow?.close();
  offlineIdentity = { base, token, at: Date.now() };
  refreshOfflineView();
  return true;
}
function broadcast() {
  for (const window of [mainWindow, settingsWindow]) {
    if (window && !window.isDestroyed() && window.webContents.getURL() === UI_URL) window.webContents.send('cv:state-changed', state());
  }
}
function safeExternal(url) {
  try { return ['http:', 'https:'].includes(new URL(url).protocol); } catch (_) { return false; }
}

async function openSettings() {
  if (!mainWindow || mainWindow.isDestroyed()) return;
  if (mainWindow.webContents.getURL() === UI_URL) { mainWindow.show(); mainWindow.focus(); return; }
  if (settingsWindow && !settingsWindow.isDestroyed()) { settingsWindow.show(); settingsWindow.focus(); return; }
  settingsWindow = new BrowserWindow({
    parent: mainWindow, width: 820, height: 850, minWidth: 620, minHeight: 700,
    title: t('Connexion au serveur · CinéVault'), icon: path.join(ROOT, 'assets/cinevault.ico'),
    backgroundColor: appearanceBackground(), autoHideMenuBar: true,
    webPreferences: { preload: path.join(ROOT, 'preload.js'), nodeIntegration: false, contextIsolation: true, sandbox: true }
  });
  settingsWindow.setMenu(null);
  settingsWindow.on('closed', () => { settingsWindow = null; });
  settingsWindow.webContents.setWindowOpenHandler(() => ({ action: 'deny' }));
  settingsWindow.webContents.on('will-navigate', event => event.preventDefault());
  await settingsWindow.loadURL(UI_URL);
}

function queueInvitation(invitation) {
  if (invitation) pendingInvitation = invitation;
  if (mainWindow && !mainWindow.isDestroyed() && !STARTUP_CHECK) {
    if (mainWindow.isMinimized()) mainWindow.restore();
    mainWindow.show();
    mainWindow.focus();
  }
  if (invitation && readyForInvitations && !busy) void connect(settings);
}

async function openInvitationInPage(invitation) {
  if (!mainWindow || mainWindow.isDestroyed()) return false;
  const contents = mainWindow.webContents;
  if (!activeUrl || !core.sameServerAddress(activeUrl, contents.getURL())) return false;
  const origin = new URL(activeUrl).origin;
  return contents.executeJavaScript(`(() => {
    if (location.origin !== ${JSON.stringify(origin)} || document.readyState === 'loading') return false;
    const { kind, code } = ${JSON.stringify({ kind: invitation.kind, code: invitation.code })};
    if (kind === 'film') return window.CvInvitations?.openFilmFromDesktop?.(code) === true;
    return window.CvInvitations?.openFromDesktop?.(kind, code) === true;
  })()`).catch(() => false);
}

async function connect(proposed, explicit = false) {
  if (busy) return state();
  let candidate;
  try { candidate = core.validateSettings(proposed || settings); }
  catch (error) { stateError = error.message; broadcast(); return state(); }
  let invitation = pendingInvitation;
  const requested = invitation?.server;
  const savedServer = !requested || [candidate.publicUrl, candidate.localUrl].some(url => core.sameServerAddress(requested, url));
  if (explicit && !savedServer) invitation = pendingInvitation = null;
  const guest = !!invitation && !savedServer;
  busy = true; stateError = ''; broadcast();
  try {
    const matchingGuest = guest && invitedServer && core.sameServerAddress(requested, activeUrl);
    if (guest && !matchingGuest && approvedInvitation !== invitation) {
      const answer = await dialog.showMessageBox(mainWindow, {
        type: 'question', title: t('Lien partagé · CinéVault'),
        message: t('Ouvrir ce lien sur un autre serveur CinéVault ?'),
        detail: requested,
        buttons: [t('Annuler'), t('Ouvrir le lien')], defaultId: 0, cancelId: 0
      });
      if (pendingInvitation !== invitation) return state();
      if (answer.response === 1) approvedInvitation = invitation;
      else {
        pendingInvitation = invitation = null;
        if (mainWindow.webContents.getURL() !== UI_URL) return state();
      }
    }
    const reuse = invitation && !explicit && (matchingGuest || (!guest && !invitedServer));
    if (reuse && await openInvitationInPage(invitation)) {
      if (pendingInvitation === invitation) pendingInvitation = null;
      return state();
    }
    const useGuest = guest && !!invitation;
    const result = await core.findServer(useGuest ? { publicUrl: requested, localUrl: '' } : candidate,
      (url, options) => net.fetch(url, options));
    if (pendingInvitation && pendingInvitation !== invitation) return state();
    if (!result.ok) {
      stateError = useGuest ? 'Le serveur de ce lien est inaccessible. Le lien est gardé pour le prochain essai.' : result.error;
      if (useGuest && mainWindow.webContents.getURL() !== UI_URL) {
        await dialog.showMessageBox(mainWindow, { type: 'info', title: t('Lien partagé · CinéVault'), message: t(stateError) });
      }
    }
    else {
      // Remember only an address that actually reaches CinéVault; a typo cannot overwrite it.
      if (explicit && ![candidate.localUrl, candidate.publicUrl].some(value => value && [settings.localUrl, settings.publicUrl].includes(value))) forgetOffline();
      if (activeUrl && new URL(activeUrl).origin !== new URL(result.url).origin) disconnectOffline();
      if (!useGuest) settings = core.saveSettings(configFile, candidate);
      theater?.close();
      if (theater) theater.status = null;
      activeUrl = result.url;
      invitedServer = useGuest;
      await mainWindow.loadURL(invitation ? core.invitationTarget(activeUrl, invitation) : activeUrl + '/');
      if (pendingInvitation === invitation) pendingInvitation = null;
      if (settingsWindow && !settingsWindow.isDestroyed()) settingsWindow.close();
    }
  } catch (error) {
    stateError = 'Connexion impossible. Vérifie l’adresse, le port et que le serveur de la maison est allumé.';
    if (mainWindow && !mainWindow.isDestroyed() && mainWindow.webContents.getURL() !== UI_URL) await mainWindow.loadURL(UI_URL).catch(() => {});
  } finally {
    busy = false; broadcast();
    if (pendingInvitation && pendingInvitation !== invitation && readyForInvitations) void connect(settings);
  }
  return state();
}

function registerIpc() {
  ipcMain.handle('cv:appearance-get', event => isAppearanceWindow(event) ? appearanceState() : null);
  ipcMain.handle('cv:appearance-set', (event, mode) => {
    if (!isAppearanceWindow(event) || !APPEARANCE_MODES.has(mode)) return null;
    if (mode === appearanceMode) return appearanceState();
    try {
      writeJSON(appearanceFile, { mode });
    appearanceConfigured = true;
    return applyAppearance(mode);
    } catch (error) {
      logFailure('Enregistrement de l’apparence', error);
      return null;
    }
  });
  ipcMain.handle('cv:updates-get', event =>
    isRemote(event) || isTheaterCompanion(event) ? updates?.noticeState() ?? null : null);
  ipcMain.handle('cv:updates-read', (event, version) =>
    isRemote(event) || isTheaterCompanion(event) ? updates?.markRead(version) ?? null : null);
  ipcMain.handle('cv:theater-get', event => {
    const window = isRemote(event) ? mainWindow : isTheaterCompanion(event) ? theater.companion : null;
    return window ? theater.state(window) : null;
  });
  ipcMain.handle('cv:theater-open', (event, displayId) =>
    isRemote(event) || isTheaterCompanion(event) ? theater.open(displayId) : { ok: false, error: 'server_unavailable' });
  ipcMain.handle('cv:theater-close', event =>
    isRemote(event) || isTheaterCompanion(event) ? theater.close() : { ok: false, error: 'server_unavailable' });
  ipcMain.handle('cv:theater-command', (event, name, value) =>
    isTheaterCompanion(event) && theater.command(name, value));
  ipcMain.on('cv:theater-status', (event, status) => {
    if (isRemote(event)) theater.publish(status);
  });
  ipcMain.handle('cv:offline-open', async event => {
    if (!isLocal(event) && !isRemote(event)) return false;
    if (isRemote(event)) await authorizeOffline().catch(() => false);
    await openOffline();
    return true;
  });
  ipcMain.handle('cv:offline-refresh', event => isRemote(event) && authorizeOffline().catch(() => false));
  ipcMain.handle('cv:offline-logout', event => { if (isRemote(event)) forgetOffline(); });
  ipcMain.handle('cv:offline-download', async (event, item) => {
    if (!isRemote(event) || !await authorizeOffline().catch(() => false) || !isRemote(event)) {
      return { ok: false, error: 'Connecte-toi avant de télécharger.' };
    }
    return offline.enqueue(item);
  });
  ipcMain.handle('cv:offline-music-resume', async (event, id) => {
    if (!isRemote(event) || !await authorizeOffline().catch(() => false) || !isRemote(event)) return 0;
    return offline.musicResume(id);
  });
  ipcMain.handle('cv:offline-view', event => isOffline(event) ? offline.view() : null);
  ipcMain.handle('cv:offline-storage', async (event, action) => {
    if (!isOffline(event) || !['choose', 'default', 'move'].includes(action)) return {ok: false};
    try {
      if (action === 'move') {
        if (await windowIsPlaying(offlineWindow)) return {ok: false, error: 'Ferme la lecture hors ligne avant de déplacer les fichiers.'};
        return {ok: true, ...await offline.moveReady()};
      }
      if (action === 'default') { offline.setStorage(null); return {ok: true}; }
      if (storageDialogOpen) return {ok: false};
      storageDialogOpen = true;
      try {
        const selection = await dialog.showOpenDialog(offlineWindow, {
          title: t('Choisir le disque des téléchargements'), properties: ['openDirectory', 'createDirectory'],
          defaultPath: offline.storage ? path.dirname(offline.storagePath) : app.getPath('home')
        });
        if (!selection.canceled) offline.setStorage(selection.filePaths[0]);
        return {ok: true};
      } finally { storageDialogOpen = false; }
    } catch (error) {
      return {ok: false, error: error.visible ? error.message : 'Impossible d’utiliser ce dossier. Vérifie que le disque est accessible en écriture.'};
    }
  });
  ipcMain.on('cv:offline-progress', (event, value) => {
    if (isOffline(event)) {
      try { offline.progress(value); }
      catch (error) { logFailure('Unable to write offline progress', error); }
    }
  });
  ipcMain.handle('cv:offline-retry', (event, key) => isOffline(event) && offline.retry(key));
  ipcMain.handle('cv:offline-remove', (event, key) => isOffline(event) && offline.remove(key));
  const tvPlayer = () => {
    if (!nativeTv) nativeTv = require('./native-tv').create({
      window:mainWindow,folder:app.isPackaged?path.join(process.resourcesPath,'native-tv'):path.join(ROOT,'native-tv'),userData:app.getPath('userData'),
      onStart: () => updates?.suspendDownload(),
      onStatus:status=>{if(mainWindow&&!mainWindow.isDestroyed())mainWindow.webContents.send('cv:tv-status',status);}
    });
    return nativeTv;
  };
  ipcMain.handle('cv:tv-open', async (event, request) => {
    if (!isRemote(event)) return { ok: false, error: 'untrusted_origin' };
    const requestGeneration=++nativeTvRequest;
    if(process.platform!=='win32')return {ok:false,error:'platform_unavailable'};
    try {
      if(!tvPlayer().canOpen(request?.id))return {ok:false,error:'unknown_channel'};
      const token=await event.sender.executeJavaScript("localStorage.getItem('cv_token') || ''");
      if(typeof token!=='string'||!token||token.length>8192)return {ok:false,error:'authentication_required'};
      const response=await net.fetch(activeUrl+'/api/auth/me',{headers:{'X-Auth-Token':token},signal:AbortSignal.timeout(6000),redirect:'error'});
      const identity=await response.json();
      if(!response.ok||!identity.ok||!identity.user?.id)return {ok:false,error:'authentication_required'};
      if(requestGeneration!==nativeTvRequest||!isRemote(event))return {ok:false,error:'stale_request'};
      return await tvPlayer().open(request.id,request.rect,new URL(activeUrl).origin+':'+String(identity.user.id));
    }catch(error){return {ok:false,error:['unknown_channel','invalid_bounds','authentication_required'].includes(error.message)?error.message:'embedded_player_unavailable'};}
  });
  ipcMain.handle('cv:tv-resize', async (event, rect) => {if(!isRemote(event))return {ok:false};try{return nativeTv?await nativeTv.resize(rect):{ok:true};}catch{return {ok:false};}});
  ipcMain.handle('cv:tv-close', event => {if(!isRemote(event))return {ok:false};++nativeTvRequest;nativeTv?.stop();return {ok:true};});
  // Older site versions no longer launch an external browser for television.
  ipcMain.handle('cv:official-tv', () => ({ok:false,error:'reload_site_for_embedded_player'}));
  ipcMain.handle('cv:state', event => { if (!isLocal(event)) throw new Error('Accès refusé.'); return state(); });
  ipcMain.handle('cv:connect', (event, value) => { if (!isLocal(event)) throw new Error('Accès refusé.'); return connect(value, true); });
  ipcMain.handle('cv:retry', event => { if (!isLocal(event)) throw new Error('Accès refusé.'); return connect(settings); });
  ipcMain.on('cv:open-settings', event => { if (isRemote(event)) openSettings().catch(() => {}); });
  ipcMain.on('cv:learn-address', (event, report) => {
    if (!isRemote(event) || invitedServer) return;
    const learned = core.learnPublicAddress(settings, report);
    if (learned !== settings) {
      try { settings = core.saveSettings(configFile, learned); broadcast(); } catch (_) {}
    }
  });
}

const LEARN_SCRIPT = `(() => {
  if (typeof API === 'undefined' || !localStorage.getItem('cv_token') || !window.cinevaultDesktop) return;
  API.get('/api/server/addresses').then(report => window.cinevaultDesktop.learnAddress(report)).catch(() => {});
})()`;
function learnCurrentAddress() {
  if (!mainWindow || mainWindow.isDestroyed() || !activeUrl) return;
  try {
    if (new URL(mainWindow.webContents.getURL()).origin !== new URL(activeUrl).origin) return;
    mainWindow.webContents.executeJavaScript(LEARN_SCRIPT).catch(() => {});
  } catch (_) {}
}

function installWindowBehavior(window) {
  const wc = window.webContents;
  if(window===mainWindow||!mainWindow){
    wc.on('did-start-navigation',(_event,_url,inPlace,isMainFrame)=>{
      if (isMainFrame) {
        ++nativeTvRequest; nativeTv?.stop();
        if (!inPlace) {
          theater?.close();
          if (theater) theater.status = null;
        }
      }
    });
    window.on('closed',()=>{nativeTv?.destroy();nativeTv=null;});
  }
  wc.setWindowOpenHandler(details => {
    let fromServer = false;
    try { fromServer = !!activeUrl && new URL(wc.getURL()).origin === new URL(activeUrl).origin; } catch (_) {}
    if (window === mainWindow && fromServer && details.frameName === 'cvMusicPiP' && details.url === 'about:blank') {
      return {action:'allow', overrideBrowserWindowOptions:{
        title:t('CinéVault · Mini-lecteur'), width:360, height:560, minWidth:280, minHeight:160,
        ...restoreBounds(readJSON(pipFile, null), screen.getAllDisplays(), screen.getDisplayMatching(window.getBounds())),
        alwaysOnTop:true, skipTaskbar:false, autoHideMenuBar:true, maximizable:false, minimizable:false,
        frame:false, titleBarStyle:'hidden', roundedCorners:false,
        show:!SELF_TEST, backgroundColor:appearanceBackground(), icon:path.join(ROOT,'assets/cinevault.ico'),
        webPreferences:{nodeIntegration:false, contextIsolation:true, sandbox:true, partition:'persist:cinevault'}
      }};
    }
    const invitation = fromServer && core.parseInvitation(details.url);
    if (invitation) queueInvitation(invitation);
    else if (safeExternal(details.url)) shell.openExternal(details.url).catch(() => {});
    return { action: 'deny' };
  });
  wc.on('did-create-window', (child, details) => {
    if (details.frameName !== 'cvMusicPiP') return;
    musicPipWindows.add(child); child.setMenu(null);
    let saveTimer;
    const saveBounds = () => {
      clearTimeout(saveTimer);
      if (child.isDestroyed() || child.isMinimized()) return;
      try {
        const bounds = child.getBounds();
        writeJSON(pipFile, describeBounds(bounds, screen.getDisplayMatching(bounds)));
      } catch (error) { logFailure('Unable to write PiP geometry', error); }
    };
    const boundsChanged = () => { clearTimeout(saveTimer); saveTimer = setTimeout(saveBounds, 220); };
    child.on('move', boundsChanged);
    child.on('resize', boundsChanged);
    child.on('close', saveBounds);
    child.on('closed', () => clearTimeout(saveTimer));
    const pin = () => { if(!child.isDestroyed()) child.setAlwaysOnTop(true,'screen-saver'); };
    pin();child.webContents.setBackgroundThrottling(false);
    child.on('show',pin);child.on('restore',pin);child.on('blur',pin);
    window.on('restore',pin);window.on('leave-full-screen',pin);
    child.once('closed',()=>{window.removeListener('restore',pin);window.removeListener('leave-full-screen',pin);});
    child.on('closed', () => musicPipWindows.delete(child));
    child.webContents.setWindowOpenHandler(() => ({action:'deny'}));
    child.webContents.on('will-navigate', event => event.preventDefault());
    child.webContents.on('will-redirect', event => event.preventDefault());
  });
  window.on('closed', () => { for (const child of musicPipWindows) if (!child.isDestroyed()) child.close(); });
  wc.on('will-navigate', (event, url) => {
    const fromServer = activeUrl && core.sameServerAddress(wc.getURL(), activeUrl);
    const invitation = fromServer && core.parseInvitation(url);
    if (invitation) { event.preventDefault(); queueInvitation(invitation); return; }
    try { if (activeUrl && new URL(url).origin === new URL(activeUrl).origin) return; } catch (_) {}
    event.preventDefault();
    if (safeExternal(url)) shell.openExternal(url).catch(() => {});
  });
  wc.on('did-fail-load', (_event, code, _description, _url, mainFrame) => {
    if (!mainFrame || code === -3 || busy || wc.getURL() === UI_URL) return;
    stateError = 'Le serveur ne répond plus. Tu peux réessayer ou corriger son adresse.';
    disconnectOffline();
    window.loadURL(UI_URL).catch(() => {});
  });
  wc.on('did-finish-load', () => {
    learnCurrentAddress();
    if (pendingUpdateOpen && onTheaterOrigin(wc.getURL())) openUpdateNotifications();
  });
  wc.on('media-started-playing', () => {
    if (sleepBlocker == null) sleepBlocker = powerSaveBlocker.start('prevent-display-sleep');
  });
  wc.on('media-paused', () => {
    if (sleepBlocker != null) { powerSaveBlocker.stop(sleepBlocker); sleepBlocker = undefined; }
  });
  const granted = new Set();
  const trusted = origin => { try { return !!activeUrl && new URL(origin).origin === new URL(activeUrl).origin; } catch (_) { return false; } };
  const automatic = new Set(['fullscreen', 'pointerLock', 'mediaKeySystem']);
  wc.session.setPermissionCheckHandler((_webContents, permission, origin) => trusted(origin) && (automatic.has(permission) || granted.has(origin + ':' + permission)));
  wc.session.setPermissionRequestHandler(async (contents, permission, callback, details) => {
    const origin = details.requestingUrl || contents.getURL();
    if (!trusted(origin)) { callback(false); return; }
    if (automatic.has(permission)) { callback(true); return; }
    if (!['media', 'notifications', 'clipboard-read'].includes(permission)) { callback(false); return; }
    const labels = { media: 'le microphone ou la caméra', notifications: 'les notifications', 'clipboard-read': 'le presse-papiers' };
    const answer = await dialog.showMessageBox(window, {
      type: 'question', title: t('Autorisation · CinéVault'),
      message: t(`Autoriser CinéVault à utiliser ${labels[permission]} ?`),
      detail: t('Autorisation demandée par ton serveur : ' + new URL(origin).origin),
      buttons: [t('Refuser'), t('Autoriser')], defaultId: 0, cancelId: 0
    }).catch(() => ({ response: 0 }));
    if (answer.response === 1) granted.add(origin + ':' + permission);
    callback(answer.response === 1);
  });
}

async function pictureInPicture() {
  if (!mainWindow || mainWindow.isDestroyed() || !activeUrl) return;
  await mainWindow.webContents.executeJavaScript(`(async () => {
    if (window.Music?.track && !document.getElementById('player-overlay')?.classList.contains('visible')) {
      window.Music._fsPiP(); return;
    }
    const video = [...document.querySelectorAll('video')].find(v => v.readyState >= 2);
    if (!video || video.readyState < 2) return;
    if (document.pictureInPictureElement) await document.exitPictureInPicture();
    else if (document.pictureInPictureEnabled) await video.requestPictureInPicture();
  })()`, true).catch(() => {});
}
function setMenu() {
  Menu.setApplicationMenu(Menu.buildFromTemplate([
    { label: 'CinéVault', submenu: [
      { label: t('Adresse du serveur…'), accelerator: 'CmdOrCtrl+Shift+S', click: () => openSettings().catch(() => {}) },
      { label: t('Bibliothèque hors ligne'), accelerator: 'CmdOrCtrl+Shift+D', click: () => openOffline().catch(() => {}) },
      { label: t('Réessayer la connexion'), click: () => connect(settings) },
      { type: 'separator' }, { role: 'quit', label: t('Quitter') }
    ] },
    { label: t('Affichage'), submenu: [
      { role: 'reload', label: t('Actualiser') },
      { label: t('Plein écran'), accelerator: 'F11', click: () => {
        if (theater?.active) theater.close();
        else if (mainWindow && !mainWindow.isDestroyed()) mainWindow.setFullScreen(!mainWindow.isFullScreen());
      } },
      { label: t('Choisir les écrans…'), accelerator: 'CmdOrCtrl+Shift+D', click: () => {
        const window = theater?.companion || mainWindow;
        if (window && !window.isDestroyed() && onTheaterOrigin(window.webContents.getURL())) {
          window.webContents.executeJavaScript('window.CvTheater?.picker?.()', true).catch(() => {});
        }
      } },
      { label: t('Notifications de mise à jour'), click: openUpdateNotifications },
      { label: t('Image dans l’image'), accelerator: 'CmdOrCtrl+Shift+P', click: pictureInPicture },
      { type: 'separator' }, { role: 'resetZoom', label: t('Taille normale') },
      { role: 'zoomIn', label: t('Agrandir') }, { role: 'zoomOut', label: t('Réduire') }
    ] },
    { label: t('Édition'), submenu: [{ role: 'undo', label: t('Annuler') }, { role: 'redo', label: t('Rétablir') },
      { type: 'separator' }, { role: 'cut', label: t('Couper') }, { role: 'copy', label: t('Copier') },
      { role: 'paste', label: t('Coller') }, { role: 'selectAll', label: t('Tout sélectionner') }] }
  ]));
}

async function testTheaterBridge(assert) {
  const nativeScreen = theater.screen;
  const placeOutput = theater.placeOutput;
  const current = screen.getDisplayMatching(mainWindow.getBounds());
  const fixtureDisplay = { ...current, id: current.id === 135791 ? 246802 : 135791, label: 'Écran de test' };
  const primaryContents = mainWindow.webContents;
  theater.screen = {
    getAllDisplays: () => [current, fixtureDisplay],
    getDisplayMatching: () => current,
    getPrimaryDisplay: () => current
  };
  theater.placeOutput = () => {};
  try {
    const opened = await primaryContents.executeJavaScript(
      `cinevaultDesktop.theater.open(${JSON.stringify(String(fixtureDisplay.id))})`
    );
    assert.equal(opened.ok, true);
    const companionWindow = theater.companion;
    assert(companionWindow && !companionWindow.isVisible());
    assert.equal(companionWindow.webContents.session, primaryContents.session);
    assert.equal(mainWindow.webContents, primaryContents);
    const companionState = await companionWindow.webContents.executeJavaScript(`(async () => ({
      isolated: typeof require === 'undefined', muted: cinevaultDesktop.theater.isCompanion,
      state: await cinevaultDesktop.theater.state()
    }))()`);
    assert(companionState.isolated && companionState.muted);
    assert.equal(companionState.state.role, 'companion');
    assert.equal(companionState.state.outputId, String(fixtureDisplay.id));
    const session = 314159;
    await primaryContents.executeJavaScript(`(() => {
      window.cvTheaterFixture = 'kept';
      cinevaultDesktop.theater.onCommand((name,value) => { window.cvTheaterFixture = [name,value]; });
      cinevaultDesktop.theater.sendStatus({active:true,session:${session},position:22.5,duration:100});
    })()`);
    const currentState = await companionWindow.webContents.executeJavaScript('cinevaultDesktop.theater.state()');
    assert.equal(currentState.status.session, session);
    assert.equal(await companionWindow.webContents.executeJavaScript(
      `cinevaultDesktop.theater.command('seek',{position:25.75,session:${session}})`
    ), true);
    const forwarded = await primaryContents.executeJavaScript('window.cvTheaterFixture');
    assert.deepEqual(forwarded, ['seek', { position: 25.75, session }]);
    assert.equal(await companionWindow.webContents.executeJavaScript(
      `cinevaultDesktop.theater.command('seek',{position:24,session:${session - 1}})`
    ), false);
    assert.equal(await primaryContents.executeJavaScript(`cinevaultDesktop.theater.command('pause')`), false);
    const closed = await companionWindow.webContents.executeJavaScript(
      // The main process closes this window before it can deliver the IPC reply.
      `(setTimeout(() => cinevaultDesktop.theater.close(),100),true)`
    );
    assert.equal(closed, true);
    for (let attempt = 0; theater.active && attempt < 20; attempt++) {
      await new Promise(resolve => setTimeout(resolve, 30));
    }
    assert(!theater.active);
    assert.equal(mainWindow.webContents, primaryContents);
    assert.equal(await primaryContents.executeJavaScript('location.origin'), theaterOrigin());
  } finally {
    theater.close();
    theater.screen = nativeScreen;
    theater.placeOutput = placeOutput;
  }
}

async function selfTest() {
  const assert = require('node:assert/strict');
  const http = require('node:http');
  const index = APP_ARGS.indexOf('--self-test-output');
  const output = path.resolve(index >= 0 ? APP_ARGS[index + 1] : 'desktop-self-test.json');
  const report = { version: app.getVersion(), electron: process.versions.electron, chromium: process.versions.chrome, checks: [] };
  let testServer;
  try {
    mainWindow = createMainWindow({ show: false });
    await mainWindow.loadURL(UI_URL);
    assert.equal(mainWindow.webContents.session, session.fromPartition('persist:cinevault'));
    report.checks.push('Production persistent session loads the connection screen');
    const engine = await mainWindow.webContents.executeJavaScript(`({
      h264: document.createElement('video').canPlayType('video/mp4; codecs="avc1.640028"'),
      aac: document.createElement('audio').canPlayType('audio/mp4; codecs="mp4a.40.2"'),
      mp3: document.createElement('audio').canPlayType('audio/mpeg'),
      mse: typeof MediaSource !== 'undefined', pip: document.pictureInPictureEnabled,
      nodeExposed: typeof window.require !== 'undefined' || typeof window.process !== 'undefined',
      settingsBridge: typeof window.cinevaultApp?.connect === 'function'
    })`);
    assert(engine.h264 && engine.aac && engine.mp3 && engine.mse && engine.pip);
    assert(!engine.nodeExposed && engine.settingsBridge);
    report.engine = engine; report.checks.push('H264/AAC/MP3/MSE/PiP supported', 'Renderer isolated; settings bridge loaded');
    const failed = await connect({ publicUrl: 'http://127.0.0.1:1', localUrl: '' });
    assert(!failed.busy && failed.error);
    const errorUi = await mainWindow.webContents.executeJavaScript(`({errorVisible:!document.getElementById('error').hidden,retryEnabled:!document.getElementById('retry-button').disabled})`);
    assert(errorUi.errorVisible && errorUi.retryEnabled);
    report.checks.push('Unavailable server displays editable address form and enabled retry button');
    // Une minute de silence (WAV 8 kHz, 8 bits) pour essayer le téléchargement hors ligne.
    const sample = Buffer.alloc(44 + 8000 * 60, 128);
    sample.write('RIFF', 0); sample.writeUInt32LE(sample.length - 8, 4); sample.write('WAVEfmt ', 8);
    sample.writeUInt32LE(16, 16); sample.writeUInt16LE(1, 20); sample.writeUInt16LE(1, 22);
    sample.writeUInt32LE(8000, 24); sample.writeUInt32LE(8000, 28); sample.writeUInt16LE(1, 32); sample.writeUInt16LE(8, 34);
    sample.write('data', 36); sample.writeUInt32LE(sample.length - 44, 40);
    testServer = http.createServer((req, res) => {
      if (req.url === '/api/auth/me' && req.headers['x-auth-token'] === 'fixture') {
        res.setHeader('Content-Type', 'application/json');
        res.end(JSON.stringify({ ok: true, user: { id: 1, username: 'fixture' }, offline_server_id: 'fixture' }));
        return;
      }
      if (req.url === '/api/music/download/fixture?q=normal' && req.headers['x-auth-token'] === 'fixture') {
        res.setHeader('Content-Type', 'audio/wav');
        res.setHeader('Content-Length', sample.length);
        res.end(sample);
        return;
      }
      res.end('<title>CinéVault</title><main id="views-wrap"></main>');
    });
    await new Promise(resolve => testServer.listen(0, '127.0.0.1', resolve));
    const address = `http://127.0.0.1:${testServer.address().port}`;
    const result = await core.findServer({ localUrl: 'http://127.0.0.1:1', publicUrl: address }, (url, options) => net.fetch(url, options), { timeouts: [1000] });
    assert(result.ok && result.url === address); report.checks.push('Unavailable local address falls back to public address');
    const connected = await connect({ localUrl: 'http://127.0.0.1:1', publicUrl: address });
    assert(!connected.busy && !connected.error && connected.activeUrl === address);
    assert(core.readSettings(configFile, defaults).publicUrl === address);
    report.checks.push('Healthy address opens the site and is remembered across launches');
    const remote = await mainWindow.webContents.executeJavaScript(`({settingsBridge:typeof window.cinevaultApp,desktopBridge:typeof window.cinevaultDesktop?.learnAddress,nodeExposed:typeof window.require})`);
    assert(remote.settingsBridge === 'undefined' && remote.desktopBridge === 'function' && remote.nodeExposed === 'undefined');
    report.checks.push('Remote page cannot configure the application or access Node');
    await testTheaterBridge(assert);
    report.checks.push('Companion window on a simulated display uses the same site, validates commands and preserves the player renderer');
    const queued = await mainWindow.webContents.executeJavaScript(`(() => {
      localStorage.setItem('cv_token', 'fixture');
      return window.cinevaultDesktop.downloadOffline({ kind: 'music', ref: 'fixture', title: 'Titre local' });
    })()`);
    assert(queued.ok);
    await openOffline();
    const waitFor = async probe => {
      for (let attempt = 0; attempt < 100; attempt++) {
        if (await probe()) return;
        await new Promise(resolve => setTimeout(resolve, 60));
      }
      assert.fail('Offline fixture did not reach the expected state.');
    };
    await waitFor(() => offline.view().items[0]?.state === 'ready');
    disconnectOffline();
    await waitFor(() => offlineWindow.webContents.executeJavaScript(`!!document.querySelector('button.play')`));
    await offlineWindow.webContents.executeJavaScript(`document.querySelector('button.play').click()`);
    await waitFor(() => offlineWindow.webContents.executeJavaScript(`document.querySelector('audio')?.readyState >= 2`));
    await offlineWindow.webContents.executeJavaScript(`document.querySelector('audio').currentTime = 37`);
    await waitFor(() => offlineWindow.webContents.executeJavaScript(`document.querySelector('audio')?.currentTime >= 37`));
    await waitFor(() => offline.view().items[0]?.position >= 37);
    offlineWindow.close();
    forgetOffline();
    report.checks.push('Offline music download, local protocol playback and seek, durable progress');
    report.ok = true;
  } catch (error) { report.ok = false; report.error = error.stack || error.message; }
  finally {
    if (mainWindow && !mainWindow.isDestroyed()) mainWindow.destroy();
    if (testServer) await new Promise(resolve => testServer.close(resolve));
    fs.mkdirSync(path.dirname(output), { recursive: true }); fs.writeFileSync(output, JSON.stringify(report, null, 2));
    app.exit(report.ok ? 0 : 1);
  }
}

async function finishStartupCheck() {
  const assert = require('node:assert/strict');
  await new Promise(resolve => setTimeout(resolve, 5000));
  assert(mainWindow && !mainWindow.isDestroyed());
  const page = await mainWindow.webContents.executeJavaScript(`({
    title:document.title,url:location.href,siteLoaded:!!document.getElementById('views-wrap'),
    addressForm:!!document.getElementById('server-form'),nodeExposed:typeof window.require !== 'undefined'
  })`);
  assert(page.siteLoaded || page.addressForm); assert(!page.nodeExposed);
  const index = APP_ARGS.indexOf('--startup-check-output');
  const output = path.resolve(index >= 0 ? APP_ARGS[index + 1] : 'desktop-startup-check.json');
  fs.mkdirSync(path.dirname(output), { recursive: true });
  fs.writeFileSync(output, JSON.stringify({ ok:true, version:app.getVersion(), windowAlive:true, uptimeMs:5000,
    persistentSession:true, protocolRegistered:mainWindow.webContents.session.protocol.isProtocolHandled('cinevault'),
    connectedUrl:activeUrl, page }, null, 2));
  app.exit(0);
}

function registerInvitationProtocol() {
  if (process.platform !== 'win32' || !app.isPackaged) return false;
  try {
    return core.ensureWindowsInvitationProtocol(app, process.execPath, process.env.PORTABLE_EXECUTABLE_FILE);
  } catch {
    return false;
  }
}

const primaryInstance = SELF_TEST || REGISTER_LINKS_ONLY || app.requestSingleInstanceLock();
if (!primaryInstance) app.quit();
else if (!SELF_TEST && !REGISTER_LINKS_ONLY) app.on('second-instance', (_event, argv) => queueInvitation(core.invitationFromArgv(argv)));

if (primaryInstance) app.whenReady().then(async () => {
  if (REGISTER_LINKS_ONLY) {
    app.exit(registerInvitationProtocol() ? 0 : 1);
    return;
  }
  if (!SELF_TEST && !STARTUP_CHECK) registerInvitationProtocol();
  initializeAppearance();
  registerLocalProtocol(session.defaultSession);
  configFile = path.join(app.getPath('userData'), 'server.json'); settings = core.readSettings(configFile, defaults);
  pipFile = path.join(app.getPath('userData'), 'music-pip.json');
  if (!SELF_TEST && !STARTUP_CHECK && process.platform === 'win32') {
    Notification.handleActivation(details => {
      if (details.arguments === UPDATE_TOAST_ARGUMENT) openUpdateNotifications();
    });
  }
  offline = new OfflineLibrary(path.join(app.getPath('userData'), 'offline'), (url, options) => net.fetch(url, options), refreshOfflineView);
  theater = new DualScreen({
    screen, primary: () => mainWindow, companion: createTheaterCompanion, origin: theaterOrigin,
    send: sendTheaterEvent, log: logFailure, show: !SELF_TEST && !STARTUP_CHECK
  });
  screen.on('display-added', () => theater.notifyDisplays());
  screen.on('display-removed', (_event, display) => theater.displayRemoved(display.id));
  screen.on('display-metrics-changed', () => theater.notifyDisplays());
  registerIpc();
  if (SELF_TEST) { await selfTest(); return; }
  mainWindow = createMainWindow({ show: !STARTUP_CHECK }); setMenu();
  await mainWindow.loadURL(UI_URL);
  readyForInvitations = true;
  await connect(settings);
  if (STARTUP_CHECK) { await finishStartupCheck(); return; }
  startUpdates();
  const addressTimer = setInterval(() => {
    learnCurrentAddress();
    if (!mainWindow || mainWindow.isDestroyed()) return;
    if (mainWindow.webContents.getURL() === UI_URL) connect(settings).catch(() => {});
    else authorizeOffline({ force: true }).catch(() => {});
  }, 60000);
  addressTimer.unref();
}).catch(async error => {
  if (REGISTER_LINKS_ONLY) { app.exit(1); return; }
  logFailure('Startup failed', error);
  if (STARTUP_CHECK) {
    const index = APP_ARGS.indexOf('--startup-check-output');
    const output = path.resolve(index >= 0 ? APP_ARGS[index + 1] : 'desktop-startup-check.json');
    fs.mkdirSync(path.dirname(output), { recursive:true });
    fs.writeFileSync(output, JSON.stringify({ok:false, error:error.stack || error.message}, null, 2));
    app.exit(1); return;
  }
  if (mainWindow && !mainWindow.isDestroyed()) {
    stateError = 'Le démarrage a rencontré une erreur. Tu peux réessayer la connexion.';
    await mainWindow.loadURL(UI_URL).then(broadcast).catch(async () => {
      await dialog.showMessageBox(mainWindow, {type:'error',title:'CinéVault',message:t('L’écran de démarrage n’a pas pu être chargé.'),detail:t('Un journal a été enregistré dans le profil de l’application.')});
    });
  } else app.quit();
});
app.on('window-all-closed', () => app.quit());
app.on('before-quit', () => {
  quitting = true;
  theater?.close({ restore: false, focus: false });
  updates?.suspendDownload();
  offline?.disconnect();
  if (sleepBlocker != null) powerSaveBlocker.stop(sleepBlocker);
});
