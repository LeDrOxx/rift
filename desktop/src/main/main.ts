import { app, BrowserWindow, clipboard, dialog, ipcMain, Menu, nativeImage, shell, Tray } from 'electron';
import { execFile } from 'node:child_process';
import { existsSync, readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import qrcode from 'qrcode-generator';
import { adminRequest } from '../../../shared/agentLocal';
import type { Action, ActionList, AgentInfo, AppInfo, PairLink, PreviewCheckResult, PreviewTarget, RunningDevice, SetupStep, Settings } from '../common/api';
import { AgentController } from './agent';
import { DesktopChat, registerChatIpc } from './chat';
import { diagnosticsReport, redact } from './diagnostics';
import { LogTail } from './logs';
import { Updater } from './updater';

const IS_MAC = process.platform === 'darwin';
const IS_WIN = process.platform === 'win32';
const TAILSCALE_DOWNLOAD = 'https://tailscale.com/download';

// One app per user: a second launch (Start menu, Dock) shows the existing window.
if (!app.requestSingleInstanceLock()) {
  app.quit();
  process.exit(0);
}

// Packaged: <resources>/runtime. Development: desktop/runtime if staged, else the checkout's agent/.
// Unpackaged runs (npm start) would otherwise show as "Electron" with Electron's icon.
app.setName('Rift');
if (process.platform === 'darwin' && !app.isPackaged) void app.whenReady().then(() => app.dock?.setIcon(join(__dirname, '..', 'build', 'icon.png')));
const bundle = app.isPackaged ? join(process.resourcesPath, 'runtime') : join(__dirname, '..', 'runtime');
if (!app.isPackaged && !existsSync(join(bundle, 'agent', 'package.json'))) process.env.RIFT_AGENT_DIR ??= join(__dirname, '..', '..', 'agent');

const agent = new AgentController(bundle);
const updater = new Updater();
const logs = new LogTail(agent.installer.logFile);
const steps = new Map<string, SetupStep>();
let win: BrowserWindow | undefined;
let tray: Tray | undefined;
let quitting = false;
/** Free chats: the Chats view and the chat window. Changes are throttled to one refresh a second. */
let chatsTimer: NodeJS.Timeout | undefined;
const chat = new DesktopChat(() => {
  chatsTimer ??= setTimeout(() => {
    chatsTimer = undefined;
    send('chats:changed', null);
  }, 1000);
});

// ---- small persisted state (userData/state.json) ----------------------------------------------

interface Persisted {
  loginItemSet?: boolean;
  preview?: Partial<Record<PreviewTarget, PreviewCheckResult>>;
}
const statePath = () => join(app.getPath('userData'), 'state.json');
function loadState(): Persisted {
  try {
    return JSON.parse(readFileSync(statePath(), 'utf8'));
  } catch {
    return {};
  }
}
function saveState(p: Persisted): void {
  try {
    writeFileSync(statePath(), JSON.stringify(p, null, 2));
  } catch {
    /* read-only profile: keep it in memory */
  }
}
let persisted: Persisted = {};

// ---- window ------------------------------------------------------------------------------------

function showWindow(view?: string): void {
  if (!win || win.isDestroyed()) createWindow();
  if (IS_MAC) void app.dock?.show();
  win!.show();
  win!.focus();
  if (view) send('navigate', view);
}

function createWindow(showOnReady = true): void {
  win = new BrowserWindow({
    width: 980,
    height: 720,
    minWidth: 760,
    minHeight: 560,
    show: false,
    // A window that was never shown counts as visible and keeps animating (~50% CPU after a hidden
    // start at login). Only then: with this off, 'ready-to-show' never fires.
    paintWhenInitiallyHidden: showOnReady,
    title: 'Rift',
    backgroundColor: '#1b1227',
    titleBarStyle: IS_MAC ? 'hiddenInset' : 'default',
    autoHideMenuBar: true,
    icon: IS_MAC ? undefined : join(__dirname, '..', 'assets', 'icon-256.png'),
    webPreferences: {
      preload: join(__dirname, 'preload.js'),
      contextIsolation: true,
      sandbox: true,
      nodeIntegration: false,
      spellcheck: false,
    },
  });
  win.loadFile(join(__dirname, 'renderer', 'index.html'));
  if (showOnReady) win.once('ready-to-show', () => win?.show());
  // The UI never navigates: links open in the user's browser.
  win.webContents.on('will-navigate', (e) => e.preventDefault());
  win.webContents.setWindowOpenHandler(({ url }) => {
    if (/^https:\/\//.test(url)) void shell.openExternal(url);
    return { action: 'deny' };
  });
  // Closing the window keeps Rift in the tray / menu bar.
  win.on('close', (e) => {
    if (quitting) return;
    e.preventDefault();
    win?.hide();
    if (IS_MAC) app.dock?.hide();
  });
}

function send(channel: string, payload: unknown): void {
  if (win && !win.isDestroyed()) win.webContents.send(channel, payload);
}

// ---- tray --------------------------------------------------------------------------------------

/** A required setup step still needs the user (optional extras don't count). */
function needsAttention(): boolean {
  return [...steps.values()].some((s) => s.status === 'action' && !s.step.startsWith('claude') && s.step !== 'git');
}

function trayImage(info: AgentInfo): Electron.NativeImage {
  const dir = join(__dirname, '..', 'assets');
  if (IS_MAC) {
    const img = nativeImage.createFromPath(join(dir, info.state === 'running' ? 'trayTemplate.png' : 'trayStoppedTemplate.png'));
    img.setTemplateImage(true);
    return img;
  }
  const name = info.state === 'running' ? (needsAttention() ? 'tray-attention' : 'tray-running') : 'tray-stopped';
  return nativeImage.createFromPath(join(dir, `${name}.png`));
}

function stateLabel(info: AgentInfo): string {
  switch (info.state) {
    case 'running':
      return `Agent running${info.version ? ` (v${info.version})` : ''}`;
    case 'starting':
      return 'Agent starting…';
    case 'stopping':
      return 'Agent stopping…';
    case 'not-installed':
      return 'Agent not installed';
    case 'dev':
      return 'Agent stopped (development build)';
    default:
      return 'Agent stopped';
  }
}

function updateTray(): void {
  const info = agent.current;
  if (!tray) {
    tray = new Tray(trayImage(info));
    tray.on('click', () => (IS_MAC ? tray?.popUpContextMenu() : showWindow()));
    tray.on('mouse-enter', () => void agent.refreshDevices());
  }
  tray.setImage(trayImage(info));
  const attention = needsAttention();
  tray.setToolTip(`Rift — ${stateLabel(info)}${attention ? ' · setup needs you' : ''}`);
  if (IS_MAC) tray.setTitle(attention && info.state === 'running' ? '!' : '');
  const running = info.state === 'running';
  const busy = info.state === 'starting' || info.state === 'stopping';
  const phones = running ? (info.phones ?? []) : [];
  const phoneItems: Electron.MenuItemConstructorOptions[] = !running
    ? []
    : phones.length
      ? phones.map((p) => ({ label: `${p.name} connected`, click: () => showWindow('phone') }))
      : [{ label: 'No phone connected', enabled: false }];
  const devices = running ? (info.devices ?? []) : [];
  const open = devices.filter((d) => !d.closing);
  const deviceItems: Electron.MenuItemConstructorOptions[] = devices.length
    ? [
        { type: 'separator' },
        { label: 'Running Devices', enabled: false },
        ...devices.map((d) => (d.closing ? { label: `${d.name} is shutting down…`, enabled: false } : { label: `Shut Down ${d.name}`, click: () => void shutdownDevices([d]) })),
        ...(open.length > 1 ? [{ label: 'Shut Down All Devices', click: () => void shutdownDevices(open) }] : []),
      ]
    : [];
  tray.setContextMenu(
    Menu.buildFromTemplate([
      { label: stateLabel(info), enabled: false },
      ...phoneItems,
      ...deviceItems,
      ...(attention ? [{ label: 'Finish setting up…', click: () => showWindow('setup') }] : []),
      { type: 'separator' },
      { label: 'Open Rift', click: () => showWindow('dashboard') },
      { label: phones.length ? 'Connect Another Phone…' : 'Connect a Phone…', enabled: running, click: () => showWindow('phone') },
      { type: 'separator' },
      { label: 'Start Agent', enabled: !running && !busy, click: () => void agentAction('start') },
      { label: 'Restart Agent', enabled: running && !busy, click: () => void agentAction('restart') },
      { label: 'Stop Agent', enabled: running && !busy, click: () => void agentAction('stop') },
      { type: 'separator' },
      { label: 'Show Logs', click: () => showWindow('logs') },
      { label: 'Copy Diagnostics', click: async () => clipboard.writeText(await diagnostics()) },
      { type: 'separator' },
      { label: 'Quit Rift', click: () => quit() },
    ]),
  );
}

async function shutdownDevices(devices: RunningDevice[]): Promise<void> {
  const failed = (await Promise.all(devices.map((d) => agent.shutdownDevice(d.id).then(() => '', (e: Error) => `${d.name}: ${e.message}`)))).filter(Boolean);
  if (failed.length) void dialog.showMessageBox({ type: 'error', message: 'Could not shut down the device', detail: failed.join('\n') });
}

function quit(): void {
  quitting = true;
  // The agent keeps running: it is the phone's connection to this computer, not part of the app.
  app.quit();
}

// ---- agent actions -----------------------------------------------------------------------------

/** Stop and restart end running Claude turns: ask first when there are any. */
async function agentAction(action: 'install' | 'start' | 'stop' | 'restart' | 'update'): Promise<AgentInfo> {
  if (action === 'stop' || action === 'restart' || action === 'update') {
    const n = await agent.busySessions();
    if (n > 0) {
      const verb = action === 'stop' ? 'Stop' : action === 'update' ? 'Update' : 'Restart';
      const r = await dialog.showMessageBox({
        type: 'warning',
        message: `${verb} the Rift agent?`,
        detail: `${n} Claude session${n === 1 ? ' is' : 's are'} working right now and will stop.`,
        buttons: [verb, 'Cancel'],
        defaultId: 1,
        cancelId: 1,
      });
      if (r.response !== 0) return agent.current;
    }
  }
  const info = await agent.act(action);
  if (info.error) void dialog.showMessageBox({ type: 'error', message: 'Rift agent', detail: `${info.error}\n\nOpen Logs in Rift for details.` });
  void runSetup(false);
  return info;
}

/** First run installs the agent; after an app update, offers to restart the agent onto the new version. */
async function ensureAgent(): Promise<void> {
  if (agent.dev) return;
  const r = await agent.ensureInstalled().catch((e: Error) => {
    void dialog.showMessageBox({ type: 'error', message: 'The Rift agent could not be installed', detail: `${e.message}\n\nOpen Logs in Rift for details.` });
    return undefined;
  });
  if (r === 'outdated') {
    const n = await agent.busySessions();
    const res = await dialog.showMessageBox({
      type: 'info',
      message: 'A newer Rift agent came with this update',
      detail: `Restart the agent to use it?${n ? ` ${n} Claude session${n === 1 ? ' is' : 's are'} working right now and will stop.` : ''}`,
      buttons: ['Update Now', 'Later'],
      defaultId: n ? 1 : 0,
      cancelId: 1,
    });
    if (res.response === 0) await agent.act('update');
  }
  await agent.refresh();
}

// ---- setup -------------------------------------------------------------------------------------

let setupRun: Promise<SetupStep[]> | undefined;
let accountOk = false;

async function runSetup(fix: boolean | 'reset-serve'): Promise<SetupStep[]> {
  // One run at a time: a plain refresh shares a running one, a fix waits and runs its own.
  while (setupRun) {
    const r = await setupRun;
    if (!fix) return r;
  }
  setupRun = agent.installer
    .setup(
      fix,
      (s) => {
        // The Claude login check starts Claude Code once; skip it after it succeeded.
        if (s.step === 'claude.login' && s.status === 'skipped' && accountOk) return;
        if (s.step === 'claude.login' && s.status === 'ok') accountOk = true;
        steps.set(s.step, s);
        send('setup:step', s);
      },
      accountOk,
    )
    .then(() => {
      updateTray();
      return [...steps.values()];
    })
    .finally(() => (setupRun = undefined));
  return setupRun;
}

// ---- helpers -----------------------------------------------------------------------------------

function qrSvg(text: string): string {
  const qr = qrcode(0, 'M');
  qr.addData(text);
  qr.make();
  return qr.createSvgTag({ cellSize: 5, margin: 2, scalable: true });
}

function exec(file: string, args: string[], timeout = 20_000): Promise<{ code: number; out: string }> {
  return new Promise((resolve) => {
    execFile(file, args, { timeout, windowsHide: true, env: { ...process.env, TERM: process.env.TERM ?? 'dumb' } }, (err, stdout, stderr) =>
      resolve({ code: err ? 1 : 0, out: `${stdout}${stderr}` }),
    );
  });
}

function tailscaleCli(): string {
  if (IS_WIN) return join(process.env.ProgramFiles ?? 'C:\\Program Files', 'Tailscale', 'tailscale.exe');
  if (IS_MAC && existsSync('/Applications/Tailscale.app/Contents/MacOS/Tailscale')) return '/Applications/Tailscale.app/Contents/MacOS/Tailscale';
  return 'tailscale';
}

/** Opens the Tailscale app so the user can sign in. False if it isn't installed. */
async function openTailscale(): Promise<boolean> {
  if (IS_MAC) return (await exec('/usr/bin/open', ['-a', 'Tailscale'])).code === 0;
  if (IS_WIN) {
    const ipn = join(process.env.ProgramFiles ?? 'C:\\Program Files', 'Tailscale', 'tailscale-ipn.exe');
    if (!existsSync(ipn)) return false;
    execFile(ipn, [], { windowsHide: false }).unref();
    return true;
  }
  return false;
}

async function diagnostics(): Promise<string> {
  const serve = await exec(tailscaleCli(), ['serve', 'status']);
  return diagnosticsReport({
    appVersion: app.getVersion(),
    agent: agent.current,
    steps: [...steps.values()],
    preview: persisted.preview ?? {},
    serveStatus: serve.out,
    log: await logs.last(80),
  });
}

async function settings(): Promise<Settings> {
  const s = await adminRequest<{ previewMode?: Settings['previewMode'] | null; subagents?: boolean }>('/settings', {}, 5000).catch(() => undefined);
  return { launchAtLogin: app.getLoginItemSettings().openAtLogin, previewMode: s?.previewMode ?? undefined, subagents: s?.subagents === true };
}

function setLaunchAtLogin(on: boolean): void {
  if (!app.isPackaged) return;
  app.setLoginItemSettings({ openAtLogin: on, args: IS_WIN ? ['--hidden'] : [] });
}

// ---- IPC ---------------------------------------------------------------------------------------

function registerIpc(): void {
  const handle = (ch: string, fn: (...a: any[]) => unknown) => ipcMain.handle(ch, (_e, ...a) => fn(...a));
  handle('app', (): AppInfo => ({ version: app.getVersion(), platform: process.platform, computer: IS_MAC ? 'Mac' : 'PC' }));
  handle('agent', () => agent.refresh());
  handle('agent:action', (a: string) => {
    if (!['install', 'start', 'stop', 'restart', 'update'].includes(a)) throw new Error('bad action');
    return agentAction(a as any);
  });
  handle('setup:run', (fix: unknown) => runSetup(fix === 'reset-serve' ? 'reset-serve' : fix === true));
  handle('setup:resetServe', async () => {
    const r = await dialog.showMessageBox(win!, {
      type: 'warning',
      message: 'Reset Tailscale Serve?',
      detail: 'Tailscale Serve on this computer is set up for something else. Resetting it lets your phone reach Rift, and stops anything else this computer shares through Tailscale Serve.',
      buttons: ['Reset and Turn On', 'Cancel'],
      defaultId: 0,
      cancelId: 1,
    });
    if (r.response !== 0) return undefined;
    return runSetup('reset-serve');
  });
  handle('pair:link', async (): Promise<PairLink> => {
    const l = await adminRequest<{ url: string; host: string }>('/pair-link');
    return { ...l, qrSvg: qrSvg(l.url) };
  });
  handle('pair:tailscaleQr', () => qrSvg(TAILSCALE_DOWNLOAD));
  handle('devices', async () => ((await adminRequest<any[]>('/devices').catch(() => [])) as any[]).filter((d) => !d.revoked));
  handle('devices:revoke', async (id: string) => {
    const r = await dialog.showMessageBox(win!, { type: 'warning', message: 'Remove this device?', detail: 'It will have to scan a new pairing code to connect again.', buttons: ['Remove', 'Cancel'], defaultId: 1, cancelId: 1 });
    if (r.response === 0) await adminRequest('/revoke', { id: String(id) });
  });
  handle('connections', () => adminRequest('/connections', {}, 5000).catch(() => []));
  handle('streams', () => adminRequest('/streams', {}, 5000).catch(() => ({ source: { width: 0, height: 0 }, peers: [] })));
  handle('usage', (force: boolean) => adminRequest('/usage', { force: force === true }, 60_000).catch(() => undefined));
  handle('preview:check', async (target: PreviewTarget, boot: boolean) => {
    const t: PreviewTarget = target === 'android' || target === 'ios' ? target : 'web';
    let r: PreviewCheckResult;
    try {
      // Booting a simulator or emulator can take a few minutes.
      r = await adminRequest<PreviewCheckResult>('/preview-check', { target: t, boot: !!boot }, boot ? 420_000 : 120_000);
    } catch (e) {
      r = { ok: false, target: t, frames: 0, keyframes: 0, rtpPackets: 0, kb: 0, code: 'agent', error: (e as Error).message };
    }
    // "Not started" isn't a result worth remembering.
    if (r.code !== 'not-booted' && r.code !== 'busy') {
      persisted.preview = { ...persisted.preview, [t]: { ...r, at: Date.now() } };
      saveState(persisted);
    }
    return r;
  });
  handle('preview:last', () => persisted.preview ?? {});
  handle('logs:read', (n: number) => logs.last(Math.min(Math.max(Number(n) || 500, 1), 5000)));
  handle('logs:openFolder', () => shell.openPath(join(agent.installer.logFile, '..')));
  handle('diagnostics', () => diagnostics());
  handle('copy', (t: string) => clipboard.writeText(redact(String(t))));
  handle('openExternal', (url: string) => {
    if (!/^https:\/\//.test(String(url))) throw new Error('Only https links open from Rift');
    return shell.openExternal(String(url));
  });
  handle('openTailscale', () => openTailscale());
  handle('settings', () => settings());
  handle('settings:set', async (s: Partial<Settings>) => {
    if (typeof s.launchAtLogin === 'boolean') setLaunchAtLogin(s.launchAtLogin);
    if (s.previewMode && ['mobile', 'web', 'both'].includes(s.previewMode)) {
      await adminRequest('/settings', { previewMode: s.previewMode }, 5000);
      void runSetup(false);
    }
    if (typeof s.subagents === 'boolean') await adminRequest('/settings', { subagents: s.subagents }, 5000);
    return settings();
  });
  handle('actions', () => adminRequest<ActionList>('/actions/list'));
  handle('actions:save', (a: Partial<Action>) => adminRequest('/actions/save', a));
  handle('actions:confirm-background', async () => {
    const r = await dialog.showMessageBox(win!, { type: 'question', message: 'Run it in the background?', detail: "If the script needs your input, such as a name, a yes or no, or a password, it won't work: there is nowhere to type the answer.", buttons: [`Keep ${process.platform === 'win32' ? 'PowerShell' : 'Terminal'} window`, 'Run in background'], defaultId: 0, cancelId: 0 });
    return r.response === 1;
  });
  const action = async (id: unknown) => (await adminRequest<ActionList>('/actions/list')).actions.find((a) => a.id === id);
  handle('actions:delete', async (id: unknown) => {
    const a = await action(id);
    if (!a) return true;
    const r = await dialog.showMessageBox(win!, { type: 'warning', message: a.draft ? `Discard "${a.name}"?` : `Delete "${a.name}"?`, detail: 'It is removed from this computer and every phone.', buttons: [a.draft ? 'Discard' : 'Delete', 'Cancel'], defaultId: 1, cancelId: 1 });
    if (r.response !== 0) return false;
    await adminRequest('/actions/delete', { id: a.id });
    return true;
  });
  handle('actions:run', async (id: unknown, on?: unknown) => {
    const a = await action(id);
    if (a?.confirm) {
      const r = await dialog.showMessageBox(win!, { type: 'question', message: `Run "${a.name}"?`, detail: a.control && ['sleep', 'restart', 'shutdown'].includes(a.control) ? "Your phone can't reach this computer again until someone wakes it or signs in." : 'This runs on this computer right away.', buttons: ['Run', 'Cancel'], defaultId: 0, cancelId: 1 });
      if (r.response !== 0) return false;
    }
    await adminRequest('/actions/run', { id: String(id), confirmed: !!a?.confirm, ...(typeof on === 'boolean' ? { on } : {}) });
    return true;
  });
  handle('actions:stop', async (id: unknown) => {
    const a = await action(id);
    let close = false;
    // On Windows the window goes with the script.
    if (process.platform === 'darwin' && a?.run?.state === 'running' && a.run.window) {
      const r = await dialog.showMessageBox(win!, { type: 'question', message: `Stop "${a.name}"?`, detail: 'It runs in a Terminal window. Close that window too?', buttons: ['Stop and close window', 'Stop, keep window', 'Cancel'], defaultId: 0, cancelId: 2 });
      if (r.response === 2) return;
      close = r.response === 0;
    }
    await adminRequest('/actions/stop', { id: String(id), close });
  });
  handle('actions:input', (id: unknown, text: unknown) => adminRequest('/actions/input', { id: String(id), text: String(text) }));
  handle('actions:log', (id: unknown) => adminRequest('/actions/log', { id: String(id) }));
  handle('actions:apps', () => adminRequest('/actions/apps'));
  handle('actions:shortcuts', () => adminRequest('/actions/shortcuts'));
  handle('actions:folder', async () => {
    const r = await dialog.showOpenDialog(win!, { properties: ['openDirectory'] });
    if (r.canceled || !r.filePaths[0]) return undefined;
    // Scripts only run in the home folder or an allowed one (same rule as projects).
    await adminRequest('/roots/add', { path: r.filePaths[0] });
    return r.filePaths[0];
  });
  handle('actions:pick-file', async () => {
    const r = await dialog.showOpenDialog(win!, { message: 'Pick the script to run', properties: ['openFile'] });
    return r.canceled ? undefined : r.filePaths[0];
  });
  // macOS may first ask whether Rift Agent can read that folder: give the user time to answer.
  handle('actions:file', (path: unknown) => adminRequest('/actions/file', { path: String(path) }, 120_000));
  handle('chats', () => chat.list());
  handle('chats:open', (id: unknown) => chat.open(typeof id === 'string' && id ? id : undefined));
  handle('chats:terminal', (id: unknown, sdk: unknown) => chat.continueInTerminal(String(id), String(sdk)));
  handle('chats:desktop', (id: unknown, sdk: unknown) => chat.continueInDesktopApp(String(id), String(sdk)));
  registerChatIpc(chat);
  handle('update', () => updater.state);
  handle('update:check', () => updater.check());
  handle('update:install', () => {
    quitting = true;
    updater.install();
  });
}

// ---- lifecycle ---------------------------------------------------------------------------------

app.on('second-instance', () => showWindow());
app.on('activate', () => showWindow());
app.on('before-quit', () => {
  quitting = true;
  chat.dispose();
});
// Keep running in the tray with every window closed.
app.on('window-all-closed', () => undefined);

app.whenReady().then(async () => {
  app.setAppUserModelId('com.rift.desktop');
  Menu.setApplicationMenu(
    IS_MAC
      ? Menu.buildFromTemplate([
          { role: 'appMenu' },
          { role: 'editMenu' },
          { label: 'View', submenu: [{ role: 'reload' }, { role: 'toggleDevTools' }, { type: 'separator' }, { role: 'resetZoom' }, { role: 'zoomIn' }, { role: 'zoomOut' }] },
          { role: 'windowMenu' },
        ])
      : null,
  );
  persisted = loadState();
  // Start with the login session by default (asked once; the toggle lives in Settings).
  if (!persisted.loginItemSet) {
    setLaunchAtLogin(true);
    persisted.loginItemSet = true;
    saveState(persisted);
  }
  registerIpc();

  agent.on('change', (info: AgentInfo) => {
    updateTray();
    send('agent', info);
  });
  updater.on('change', (u) => send('update', u));
  logs.start((text) => send('logs:lines', text));

  const hidden = process.argv.includes('--hidden') || (IS_MAC && app.getLoginItemSettings().wasOpenedAtLogin);
  createWindow(!hidden);
  if (hidden && IS_MAC) app.dock?.hide();
  updateTray();
  agent.startPolling();
  await ensureAgent();
  void runSetup(false);
  void updater.init();
  // Re-check setup now and then so the tray notices a Tailscale sign-out or a lost Serve.
  setInterval(() => void runSetup(false), 5 * 60_000).unref();
});
