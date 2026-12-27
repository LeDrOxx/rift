/**
 * Rift Desktop's chat: the free chats (Claude in the home folder, started from the phone) listed in
 * the Chats view, and a window that opens one in the same chat UI as the VS Code and JetBrains
 * plugins (vscode/webview, bundled into dist/chat). "Continue in Terminal" hands a chat over to
 * the Claude Code CLI instead; "Continue in Claude Desktop" hands it to Anthropic's desktop app.
 */
import { app, BrowserWindow, clipboard, ClipboardItem, dialog, ipcMain, safeStorage, shell } from 'electron';
import { execFile, spawn } from 'node:child_process';
import { existsSync, mkdirSync, readFileSync, realpathSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { homedir, hostname } from 'node:os';
import { delimiter, extname, join } from 'node:path';
import { RiftClient, RpcError, type SocketFactory, type TokenStore } from '../../../shared/agentClient';
import { outsidePath, parseFileRef } from '../../../shared/filePath';
import type { FreeChat } from '../common/api';

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/** Files that are safe to open in their app. Anything else could be a script the system would run. */
const VIEWABLE = new Set(
  'png jpg jpeg gif webp bmp heic pdf csv tsv txt md mp4 mov webm mp3 wav m4a docx xlsx pptx'.split(' ').map((e) => `.${e}`),
);

/** The device token, encrypted with the OS keychain (safeStorage) in the app's profile. */
class SafeTokenStore implements TokenStore {
  private file = () => join(app.getPath('userData'), 'chat-token.bin');
  async get(): Promise<string | undefined> {
    try {
      const raw = readFileSync(this.file());
      return safeStorage.isEncryptionAvailable() ? safeStorage.decryptString(raw) : undefined;
    } catch {
      return undefined;
    }
  }
  async set(token: string): Promise<void> {
    // Without OS encryption the token isn't stored: the app pairs again next launch.
    if (!safeStorage.isEncryptionAvailable()) return;
    mkdirSync(app.getPath('userData'), { recursive: true });
    writeFileSync(this.file(), safeStorage.encryptString(token), { mode: 0o600 });
  }
  async clear(): Promise<void> {
    rmSync(this.file(), { force: true });
  }
}

export class DesktopChat {
  private client?: RiftClient;
  private win?: BrowserWindow;
  /** Messages for the chat page until it says `ready`. */
  private pending: unknown[] = [];
  private ready = false;

  constructor(private onListChanged: () => void) {}

  /** Connects lazily: the agent may not be installed yet when the app starts. */
  private ensureClient(): RiftClient {
    if (this.client) return this.client;
    const c = new RiftClient(new SafeTokenStore(), {
      kind: 'desktop',
      deviceName: `Rift Desktop (${hostname().replace(/\.local$/, '')})`,
      WebSocket: (globalThis as any).WebSocket as SocketFactory,
    });
    c.on('state', () => {
      this.sendInit();
      this.onListChanged();
    });
    c.on('event', (ev: any) => {
      this.post({ t: 'event', ev });
      if (ev.type === 'session.state' || ev.type === 'user.message' || ev.type === 'turn.result') this.onListChanged();
    });
    c.start();
    this.client = c;
    return c;
  }

  private home(): string | undefined {
    return this.client?.hello?.host?.home;
  }

  private async connected(): Promise<RiftClient> {
    const c = this.ensureClient();
    if (c.state === 'connected') return c;
    // Wait briefly for the first connection.
    await new Promise<void>((resolve) => {
      const t = setTimeout(resolve, 6000);
      const on = (s: string) => {
        if (s !== 'connected') return;
        clearTimeout(t);
        c.off('state', on);
        resolve();
      };
      c.on('state', on);
    });
    if ((c.state as string) !== 'connected') throw new Error(c.lastError ?? 'The Rift agent is not running.');
    return c;
  }

  /** Free chats, newest first. */
  async list(): Promise<FreeChat[]> {
    const c = await this.connected();
    const home = this.home();
    if (!home) throw new Error('Update the Rift agent to see chats here.');
    const r = (await c.call('session.list', { project: home })) as any[];
    return r.slice(0, 50).map((s) => ({ id: s.id, sdkSessionId: s.sdkSessionId, title: s.title, state: s.state, updatedAt: s.updatedAt, origin: s.origin }));
  }

  /** Opens (or focuses) the chat window on a session, or a new chat. */
  async open(sessionId?: string): Promise<void> {
    await this.connected();
    if (!this.win || this.win.isDestroyed()) this.createWindow();
    this.win!.show();
    this.win!.focus();
    this.post(sessionId ? { t: 'action', name: 'openSession', session: sessionId } : { t: 'action', name: 'newSession' });
  }

  /**
   * Hands a chat to the Claude Code CLI: Rift lets go of the session (so two Claudes don't write
   * to it), then the system terminal opens in the home folder running `claude --resume <id>`.
   */
  async continueInTerminal(sessionId: string, sdkSessionId: string): Promise<void> {
    if (!UUID.test(sdkSessionId)) throw new Error("This chat hasn't started yet, so there's nothing to continue.");
    const c = await this.connected();
    await c.call('session.close', { id: sessionId }).catch((e) => {
      if (!(e instanceof RpcError && e.code === 'NOT_FOUND')) throw e;
    });
    const home = homedir();
    await openTerminal(home, ['claude', '--resume', sdkSessionId]);
    this.onListChanged();
  }

  /**
   * Hands a chat to Anthropic's Claude Desktop app through the CLI's own handoff
   * (`claude --resume <id> --desktop`). Rift lets go of the session first, as for the terminal.
   */
  async continueInDesktopApp(sessionId: string, sdkSessionId: string): Promise<void> {
    if (!UUID.test(sdkSessionId)) throw new Error("This chat hasn't started yet, so there's nothing to continue.");
    const claude = findClaude();
    if (!claude) throw new Error('Install Claude Code to hand chats to Claude Desktop.');
    const c = await this.connected();
    await c.call('session.close', { id: sessionId }).catch((e) => {
      if (!(e instanceof RpcError && e.code === 'NOT_FOUND')) throw e;
    });
    const argv = ['--resume', sdkSessionId, '--desktop'];
    if (process.platform !== 'darwin') {
      // `--desktop` refuses to run without a terminal, and Windows has no `script`: use a visible one.
      await openTerminal(homedir(), ['claude', ...argv]);
    } else {
      // `--desktop` refuses redirected output, so give it a pseudo-terminal with BSD script(1).
      // script needs a real file as stdin (a pipe/socket fails tcgetattr), hence 'ignore' (/dev/null).
      await new Promise<void>((resolve, reject) => {
        const p = spawn('/usr/bin/script', ['-q', '/dev/null', claude, ...argv], { cwd: homedir(), stdio: ['ignore', 'pipe', 'pipe'], timeout: 20_000 });
        let out = '';
        p.stdout!.on('data', (d) => (out += d));
        p.stderr!.on('data', (d) => (out += d));
        p.on('error', reject);
        p.on('close', (code) => {
          if (code === 0) return resolve();
          // eslint-disable-next-line no-control-regex
          const last = out.replace(/\x1b\[[0-9;?]*[A-Za-z]|\^D/g, '').trim().split(/\r?\n/).pop()?.trim();
          reject(new Error(last || "Couldn't open Claude Desktop. Is it installed?"));
        });
      });
    }
    this.onListChanged();
  }

  dispose(): void {
    this.client?.dispose();
  }

  // ---- the chat window (vscode/webview through a riftHost bridge) ------------------------------

  private createWindow(): void {
    this.ready = false;
    const win = new BrowserWindow({
      width: 560,
      height: 760,
      minWidth: 380,
      minHeight: 420,
      title: 'Rift Chat',
      backgroundColor: '#16161a',
      autoHideMenuBar: true,
      webPreferences: {
        preload: join(__dirname, 'chat-preload.js'),
        contextIsolation: true,
        sandbox: true,
        nodeIntegration: false,
        spellcheck: true,
      },
    });
    this.win = win;
    win.loadFile(join(__dirname, 'chat', 'chat.html'));
    win.webContents.on('will-navigate', (e) => e.preventDefault());
    win.webContents.setWindowOpenHandler(({ url }) => {
      if (/^https?:\/\//.test(url)) void shell.openExternal(url);
      return { action: 'deny' };
    });
    win.on('closed', () => {
      if (this.win === win) this.win = undefined;
      this.ready = false;
    });
  }

  private sendInit(): void {
    const c = this.client;
    if (!c) return;
    this.post({ t: 'init', project: this.home(), projectName: 'Home', general: true, state: c.state, error: c.lastError, hello: c.hello });
  }

  private post(msg: unknown): void {
    const w = this.win;
    if (!w || w.isDestroyed()) return;
    if (!this.ready) {
      this.pending.push(msg);
      return;
    }
    w.webContents.send('chat:msg', msg);
  }

  /** A file named in the chat: images and documents open in their app, the rest is shown in its folder. */
  private async openFile(ref: string): Promise<void> {
    const { path } = parseFileRef(ref);
    const home = homedir();
    try {
      const real = realpathSync(outsidePath(path, home, home)!); // the extension that counts is the real file's
      if (statSync(real).isFile() && VIEWABLE.has(extname(real).toLowerCase())) {
        const error = await shell.openPath(real);
        if (error) throw new Error(error);
      } else {
        shell.showItemInFolder(real);
      }
    } catch {
      if (this.win) void dialog.showMessageBox(this.win, { type: 'info', message: `Couldn't open ${path}`, detail: 'It may have been moved or deleted.' });
    }
  }

  /** Messages from the chat page (the same ones the VS Code extension host handles). */
  async onMessage(sender: Electron.WebContents, raw: unknown): Promise<void> {
    if (!this.win || sender !== this.win.webContents) return;
    let m: any;
    try {
      m = JSON.parse(String(raw));
    } catch {
      return;
    }
    switch (m.t) {
      case 'ready': {
        this.ready = true;
        this.sendInit();
        const queued = this.pending.splice(0);
        // The init above goes first; drop any stale init that was queued before.
        for (const q of queued) if ((q as any).t !== 'init') this.post(q);
        return;
      }
      case 'rpc': {
        const c = this.client;
        try {
          if (!c) throw new RpcError('OFFLINE', 'Not connected to the Rift agent');
          const result = await c.call(String(m.method), m.params ?? {}, m.method === 'session.send' ? 30_000 : 120_000);
          this.post({ t: 'rpcResult', id: m.id, result });
        } catch (e) {
          const err = e instanceof RpcError ? { code: e.code, message: e.message, data: e.data } : { code: 'ERROR', message: (e as Error).message };
          this.post({ t: 'rpcResult', id: m.id, error: err });
        }
        return;
      }
      case 'openExternal':
        if (/^(?:https?|mailto):/i.test(String(m.url))) await shell.openExternal(String(m.url));
        return;
      case 'copy':
        await clipboard.write([new ClipboardItem({ 'text/plain': String(m.text ?? ''), ...(typeof m.html === 'string' ? { 'text/html': m.html } : {}) })]);
        return;
      case 'openPlan': {
        // No editor here: show the plan (or an email) as a Markdown file in the default app.
        if (typeof m.markdown !== 'string') return;
        const dir = join(app.getPath('temp'), 'rift-plans');
        mkdirSync(dir, { recursive: true });
        const kind = m.title === 'Email' ? 'email' : 'plan';
        const file = join(dir, `${kind}-${Date.now()}.md`);
        writeFileSync(file, m.markdown);
        await shell.openPath(file);
        return;
      }
      case 'openFile':
      case 'openFileRef':
        await this.openFile(String((m.t === 'openFile' ? m.path : m.ref) ?? ''));
        return;
      case 'command':
        if (m.id === 'rift.reconnect') this.client?.reconnectNow();
        return;
      default:
        // Diffs and editor features need a project; a free chat has none.
        return;
    }
  }
}

/** Opens the system terminal in `cwd` running `argv` (validated by the caller; never a shell string from outside). */
function openTerminal(cwd: string, argv: string[]): Promise<void> {
  const run = (file: string, args: string[]) =>
    new Promise<void>((resolve, reject) => execFile(file, args, { cwd, windowsHide: false }, (err) => (err ? reject(err) : resolve())));
  if (process.platform === 'darwin') {
    // Terminal.app only takes a command line; every part is a UUID or a fixed word (checked above).
    const line = `cd ${JSON.stringify(cwd)} && ${argv.join(' ')}`;
    return run('/usr/bin/osascript', ['-e', `tell application "Terminal" to do script ${JSON.stringify(line)}`, '-e', 'tell application "Terminal" to activate']);
  }
  if (process.platform === 'win32') {
    const wt = join(process.env.LOCALAPPDATA ?? '', 'Microsoft', 'WindowsApps', 'wt.exe');
    if (existsSync(wt)) return run(wt, ['-d', cwd, ...argv]);
    const ps = join(process.env.SystemRoot ?? 'C:\\Windows', 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe');
    return run(ps, ['-NoProfile', '-Command', `Start-Process powershell -WorkingDirectory '${cwd.replace(/'/g, "''")}' -ArgumentList '-NoExit','-Command','${argv.join(' ')}'`]);
  }
  return run('x-terminal-emulator', ['-e', ...argv]);
}

/** The user's Claude Code CLI: the native installer's `~/.local/bin`, then PATH (as `agent/src/claudeBin.ts`). */
function findClaude(): string | undefined {
  const exe = process.platform === 'win32' ? 'claude.exe' : 'claude';
  const dirs = [join(homedir(), '.local', 'bin'), ...(process.env.PATH ?? '').split(delimiter)].filter(Boolean);
  return dirs.map((d) => join(d, exe)).find((p) => existsSync(p));
}

/** Wires the chat window's IPC (only messages from the chat window itself are accepted). */
export function registerChatIpc(chat: DesktopChat): void {
  ipcMain.on('chat:post', (e, raw) => void chat.onMessage(e.sender, raw));
}
