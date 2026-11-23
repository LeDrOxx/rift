import { contextBridge, ipcRenderer } from 'electron';

/**
 * The chat window's only bridge: the shared chat UI (vscode/webview) talks to its host through
 * `window.riftHost.postMessage(json)`, and receives host messages as window `message` events.
 */
contextBridge.exposeInMainWorld('riftHost', {
  postMessage: (json: string) => ipcRenderer.send('chat:post', String(json)),
});
ipcRenderer.on('chat:msg', (_e, msg) => window.postMessage(msg, '*'));
