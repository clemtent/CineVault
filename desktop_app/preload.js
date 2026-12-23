'use strict';
const { contextBridge, ipcRenderer } = require('electron');

function listen(channel, callback) {
  const listener = (_event, ...values) => callback(...values);
  ipcRenderer.on(channel, listener);
  return () => ipcRenderer.removeListener(channel, listener);
}

const appearance = {
  state: () => ipcRenderer.invoke('cv:appearance-get'),
  set: mode => ipcRenderer.invoke('cv:appearance-set', mode),
  onState: callback => listen('cv:appearance-changed', callback)
};

if (location.href === 'cinevault://app/offline.html') {
  contextBridge.exposeInMainWorld('cinevaultOffline', {
    appearance,
    getState: () => ipcRenderer.invoke('cv:offline-view'),
    storage: action => ipcRenderer.invoke('cv:offline-storage', action),
    onState: callback => {
      const listener = (_event, state) => callback(state);
      ipcRenderer.on('cv:offline-state', listener);
      return () => ipcRenderer.removeListener('cv:offline-state', listener);
    },
    record: value => ipcRenderer.send('cv:offline-progress', value),
    retry: key => ipcRenderer.invoke('cv:offline-retry', key),
    remove: key => ipcRenderer.invoke('cv:offline-remove', key)
  });
} else if (location.protocol === 'cinevault:' && location.hostname === 'app') {
  contextBridge.exposeInMainWorld('cinevaultApp', {
    appearance,
    getState: () => ipcRenderer.invoke('cv:state'),
    connect: settings => ipcRenderer.invoke('cv:connect', { publicUrl: settings.publicUrl, localUrl: settings.localUrl }),
    retry: () => ipcRenderer.invoke('cv:retry'),
    openOffline: () => ipcRenderer.invoke('cv:offline-open'),
    onState: callback => {
      const listener = (_event, state) => callback(state);
      ipcRenderer.on('cv:state-changed', listener);
      return () => ipcRenderer.removeListener('cv:state-changed', listener);
    }
  });
} else {
  contextBridge.exposeInMainWorld('cinevaultDesktop', {
    appearance,
    updates: {
      state: () => ipcRenderer.invoke('cv:updates-get'),
      markRead: version => ipcRenderer.invoke('cv:updates-read', version),
      onState: callback => listen('cv:updates-state', callback),
      onOpen: callback => listen('cv:updates-open', callback)
    },
    theater: {
      isCompanion: process.argv.includes('--cv-theater-companion'),
      state: () => ipcRenderer.invoke('cv:theater-get'),
      open: displayId => ipcRenderer.invoke('cv:theater-open', String(displayId)),
      close: () => ipcRenderer.invoke('cv:theater-close'),
      command: (name, value) => ipcRenderer.invoke('cv:theater-command', name, value),
      sendStatus: status => ipcRenderer.send('cv:theater-status', status),
      onState: callback => listen('cv:theater-state', callback),
      onStatus: callback => listen('cv:theater-status', callback),
      onCommand: callback => listen('cv:theater-command', callback)
    },
    openTv: (id,rect) => ipcRenderer.invoke('cv:tv-open',{id:typeof id==='string'?id:'',rect}),
    resizeTv: rect => ipcRenderer.invoke('cv:tv-resize',rect),
    closeTv: () => ipcRenderer.invoke('cv:tv-close'),
    onTvStatus: callback => {const listener=(_event,status)=>callback(status);ipcRenderer.on('cv:tv-status',listener);return()=>ipcRenderer.removeListener('cv:tv-status',listener);},
    openOfficialTv: id => ipcRenderer.invoke('cv:official-tv', typeof id === 'string' ? id : ''),
    openServerSettings: () => ipcRenderer.send('cv:open-settings'),
    openOffline: () => ipcRenderer.invoke('cv:offline-open'),
    refreshOffline: () => ipcRenderer.invoke('cv:offline-refresh'),
    logoutOffline: () => ipcRenderer.invoke('cv:offline-logout'),
    downloadOffline: item => ipcRenderer.invoke('cv:offline-download', item),
    offlineMusicResume: id => ipcRenderer.invoke('cv:offline-music-resume', id),
    learnAddress: report => ipcRenderer.send('cv:learn-address', {
      ok: !!report?.ok, public_ip: report?.public_ip, port: report?.port
    })
  });
}
