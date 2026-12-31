import { contextBridge, ipcRenderer, webUtils } from 'electron';
import type { RiftApi } from '../common/api';

/** Subscribes to a main → renderer channel; returns the unsubscribe function. */
function on<T>(channel: string, cb: (v: T) => void): () => void {
  const fn = (_e: unknown, v: T) => cb(v);
  ipcRenderer.on(channel, fn);
  return () => ipcRenderer.removeListener(channel, fn);
}

const invoke = (ch: string, ...a: unknown[]) => ipcRenderer.invoke(ch, ...a);

// The renderer gets only these calls: no Node, no generic IPC.
const api: RiftApi = {
  app: () => invoke('app'),
  agent: () => invoke('agent'),
  agentAction: (a) => invoke('agent:action', a),
  runSetup: (fix) => invoke('setup:run', fix),
  resetServe: () => invoke('setup:resetServe'),
  onSetupStep: (cb) => on('setup:step', cb),
  pairLink: () => invoke('pair:link'),
  tailscaleQr: () => invoke('pair:tailscaleQr'),
  devices: () => invoke('devices'),
  revoke: (id) => invoke('devices:revoke', id),
  connections: () => invoke('connections'),
  streams: () => invoke('streams'),
  usage: (force) => invoke('usage', !!force),
  previewCheck: (t, boot) => invoke('preview:check', t, boot),
  lastPreviewChecks: () => invoke('preview:last'),
  readLog: (n) => invoke('logs:read', n),
  onLogLines: (cb) => on('logs:lines', cb),
  openLogFolder: () => invoke('logs:openFolder'),
  diagnostics: () => invoke('diagnostics'),
  copy: (t) => invoke('copy', t),
  openExternal: (u) => invoke('openExternal', u),
  openTailscale: () => invoke('openTailscale'),
  settings: () => invoke('settings'),
  setSettings: (s) => invoke('settings:set', s),
  update: () => invoke('update'),
  checkForUpdates: () => invoke('update:check'),
  installUpdate: () => invoke('update:install'),
  onUpdate: (cb) => on('update', cb),
  onAgent: (cb) => on('agent', cb),
  onNavigate: (cb) => on('navigate', cb),
  actions: () => invoke('actions'),
  saveAction: (a) => invoke('actions:save', a),
  confirmBackground: () => invoke('actions:confirm-background'),
  deleteAction: (id) => invoke('actions:delete', id),
  runAction: (id, on) => invoke('actions:run', id, on),
  stopAction: (id) => invoke('actions:stop', id),
  actionLog: (id) => invoke('actions:log', id),
  actionInput: (id, text) => invoke('actions:input', id, text),
  installedApps: () => invoke('actions:apps'),
  appleShortcuts: () => invoke('actions:shortcuts'),
  pickActionFolder: () => invoke('actions:folder'),
  pickScriptFile: () => invoke('actions:pick-file'),
  scriptFile: (path) => invoke('actions:file', path),
  droppedPath: (file) => webUtils.getPathForFile(file),
  chats: () => invoke('chats'),
  openChat: (id) => invoke('chats:open', id),
  continueInTerminal: (id, sdk) => invoke('chats:terminal', id, sdk),
  continueInDesktopApp: (id, sdk) => invoke('chats:desktop', id, sdk),
  onChatsChanged: (cb) => on('chats:changed', cb),
};

contextBridge.exposeInMainWorld('rift', api);
