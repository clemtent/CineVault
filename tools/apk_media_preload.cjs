const {contextBridge,ipcRenderer}=require('electron');
contextBridge.exposeInMainWorld('CineMedia',{postMessage:value=>ipcRenderer.send('cv-apk-media',value)});
