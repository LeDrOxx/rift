import * as vscode from 'vscode';
import { basename, extname, isAbsolute, join, relative, sep } from 'node:path';
import { mkdir, writeFile } from 'node:fs/promises';
import { homedir, tmpdir } from 'node:os';
import { randomBytes } from 'node:crypto';
import { NOT_RUNNING, RiftClient, RpcError } from './client';
import { allowWorkspace, registerClaudeSetup } from './desktop';
import { FileIcons } from './fileIcons';
import { parseFileRef } from '../../shared/filePath';

const TOKEN_KEY = 'rift.deviceToken';
/** Documents VS Code can't show: they open in the system's app. */
const EXTERNAL = new Set(['.pdf', '.docx', '.xlsx', '.pptx', '.heic', '.mov', '.m4a']);

/** Messages from the webview. */
type FromView =
  | { t: 'ready' }
  | { t: 'rpc'; id: number; method: string; params?: Record<string, unknown> }
  | { t: 'openFile'; path: string }
  | { t: 'openPlan'; markdown: string; title?: string }
  | { t: 'openFileRef'; ref: string }
  | { t: 'openChange'; path: string }
  | { t: 'notify'; level: 'info' | 'error'; text: string }
  | { t: 'pickFiles' }
  | { t: 'copy'; text: string }
  | { t: 'command'; id: string }
  | { t: 'openAttachment'; session: string; ref: string; name: string; kind: string }
  | { t: 'openExternal'; url: string }
  | { t: 'fileIcons'; names: string[] };

const VIEW_COMMANDS = new Set(['rift.setup.installClaude', 'rift.setup.claudeLogin', 'rift.openDesktop', 'rift.reconnect']);

export function activate(ctx: vscode.ExtensionContext): void {
  const client = new RiftClient({
    get: async () => ctx.secrets.get(TOKEN_KEY),
    set: async (t) => ctx.secrets.store(TOKEN_KEY, t),
    clear: async () => ctx.secrets.delete(TOKEN_KEY),
  });
  registerClaudeSetup(ctx);
  const chat = new ChatPanel(ctx, client);
  client.on('state', (s: string) => s === 'connected' && void allowWorkspace());
  ctx.subscriptions.push(
    vscode.commands.registerCommand('rift.open', () => chat.open()),
    vscode.commands.registerCommand('rift.newSession', () => chat.open().then(() => chat.post({ t: 'action', name: 'newSession' }))),
    vscode.commands.registerCommand('rift.pickSession', () => chat.pickSession()),
    vscode.commands.registerCommand('rift.reconnect', () => client.reconnectNow()),
    // Like Claude Code's "Insert @-mention" (Alt+K): attach the current file or selection.
    vscode.commands.registerCommand('rift.mention', () => chat.mentionActive()),
    // Explorer context menu: attach files/folders.
    vscode.commands.registerCommand('rift.attach', (uri?: vscode.Uri, all?: vscode.Uri[]) => chat.attachUris(all?.length ? all : uri ? [uri] : [])),
    vscode.window.onDidChangeActiveTextEditor(() => chat.sendEditor()),
    vscode.window.onDidChangeTextEditorSelection(() => chat.sendEditorSoon()),
    vscode.commands.registerCommand('rift.repair', async () => {
      await ctx.secrets.delete(TOKEN_KEY);
      client.reconnectNow();
    }),
    // Reopen the panel after a window reload if it was open.
    vscode.window.registerWebviewPanelSerializer(VIEW_TYPE, { deserializeWebviewPanel: async (panel) => chat.adopt(panel) }),
    // File icons follow the user's icon theme (and its light variant).
    vscode.workspace.onDidChangeConfiguration((e) => e.affectsConfiguration('workbench.iconTheme') && chat.resetFileIcons()),
    vscode.window.onDidChangeActiveColorTheme(() => chat.resetFileIcons()),
    vscode.extensions.onDidChange(() => chat.resetFileIcons()),
    vscode.workspace.onDidChangeWorkspaceFolders(() => {
      chat.sendInit();
      void allowWorkspace();
    }),
    { dispose: () => client.dispose() },
  );
  client.start();
}

export function deactivate(): void {}

const VIEW_TYPE = 'rift.chat';

/**
 * Like Claude Code: a status bar item at the bottom; clicking it opens the chat as an editor panel
 * on the right (beside the active editor). One panel per window, kept alive when hidden.
 */
class ChatPanel {
  private panel?: vscode.WebviewPanel;
  private status: vscode.StatusBarItem;
  private sessionState = 'idle';
  private editorTimer?: NodeJS.Timeout;
  private fileIcons = new FileIcons();

  constructor(private ctx: vscode.ExtensionContext, private client: RiftClient) {
    this.status = vscode.window.createStatusBarItem('rift.status', vscode.StatusBarAlignment.Right, 1000);
    this.status.name = 'Rift';
    this.status.command = 'rift.open';
    ctx.subscriptions.push(this.status);
    this.updateStatus();
    this.status.show();
    client.on('state', () => {
      this.updateStatus();
      this.sendInit();
    });
    client.on('event', (ev) => {
      if (ev.type === 'session.state' && ev.project === this.project()) {
        this.sessionState = ev.data?.state ?? 'idle';
        this.updateStatus();
      }
      this.post({ t: 'event', ev });
    });
  }

  private updateStatus(): void {
    const s = this.client.state;
    // Agent missing or stopped: the status bar sends the user to the Rift desktop app.
    if (s === 'offline' && this.client.lastError?.startsWith(NOT_RUNNING)) {
      this.status.text = '$(debug-start) Rift: Start agent';
      this.status.tooltip = "Rift isn't running on this computer. Click to open the Rift desktop app — make sure it's installed and its setup is complete.";
      this.status.command = 'rift.openDesktop';
      this.status.backgroundColor = new vscode.ThemeColor('statusBarItem.warningBackground');
      return;
    }
    this.status.command = 'rift.open';
    const busy = this.sessionState === 'running' || this.sessionState === 'starting';
    const waiting = this.sessionState === 'waiting';
    this.status.text =
      s === 'connected' ? (busy ? '$(sync~spin) Rift' : waiting ? '$(bell-dot) Rift' : '$(rift-icon) Rift') : s === 'connecting' ? '$(loading~spin) Rift' : '$(debug-disconnect) Rift';
    this.status.tooltip =
      s === 'connected'
        ? `Rift — ${busy ? 'Claude is working' : waiting ? 'Claude is waiting for you' : 'connected'} (shared live with your phone). Click to open.`
        : s === 'connecting'
          ? 'Rift — connecting…'
          : `Rift — can't connect (${this.client.lastError ?? 'unknown error'}). Make sure the Rift desktop app is running and its setup is complete. Click to open.`;
    this.status.backgroundColor = waiting ? new vscode.ThemeColor('statusBarItem.warningBackground') : s === 'offline' ? new vscode.ThemeColor('statusBarItem.errorBackground') : undefined;
  }

  /** The project is the (first) workspace folder; the agent checks it is inside its allowed roots. */
  private project(): string | undefined {
    return vscode.workspace.workspaceFolders?.[0]?.uri.fsPath;
  }

  resetFileIcons(): void {
    this.fileIcons.reset();
    this.post({ t: 'fileIconsReset' });
  }

  post(msg: unknown): void {
    void this.panel?.webview.postMessage(msg);
  }

  sendInit(): void {
    const project = this.project();
    this.post({
      t: 'init',
      project,
      projectName: project ? vscode.workspace.workspaceFolders![0].name : undefined,
      state: this.client.state,
      error: this.client.lastError,
      hello: this.client.hello,
    });
  }

  /** Project-relative path for a file:// uri inside the project, else undefined. */
  private rel(uri: vscode.Uri): string | undefined {
    const project = this.project();
    if (!project || uri.scheme !== 'file') return undefined;
    const r = relative(project, uri.fsPath);
    return r && !r.startsWith('..') && !r.startsWith(sep) ? r.split(sep).join('/') : undefined;
  }

  /** What the editor is showing: offered as an optional "current file" attachment, like Claude Code. */
  private editorContext(): { path: string; startLine?: number; endLine?: number } | undefined {
    const ed = vscode.window.activeTextEditor;
    if (!ed) return undefined;
    const path = this.rel(ed.document.uri);
    if (!path) return undefined;
    const sel = ed.selection;
    if (sel.isEmpty) return { path };
    // A selection ending at column 0 of the next line doesn't include that line.
    const end = sel.end.character === 0 && sel.end.line > sel.start.line ? sel.end.line : sel.end.line + 1;
    return { path, startLine: sel.start.line + 1, endLine: end };
  }

  sendEditor(): void {
    // Focusing the chat panel clears activeTextEditor: keep the last file in that case.
    if (!vscode.window.activeTextEditor && this.panel?.active) return;
    this.post({ t: 'editor', file: this.editorContext() ?? null });
  }

  sendEditorSoon(): void {
    clearTimeout(this.editorTimer);
    this.editorTimer = setTimeout(() => this.sendEditor(), 150);
  }

  async mentionActive(): Promise<void> {
    const file = this.editorContext();
    await this.open();
    if (file) this.post({ t: 'attach', files: [file] });
  }

  async attachUris(uris: vscode.Uri[]): Promise<void> {
    const files = [];
    for (const u of uris) {
      const path = this.rel(u);
      if (!path) continue;
      const stat = await vscode.workspace.fs.stat(u).then((s) => s, () => undefined);
      files.push({ path, dir: stat?.type === vscode.FileType.Directory });
    }
    if (!files.length) return void vscode.window.showWarningMessage('Rift can only attach files inside the open folder.');
    await this.open();
    this.post({ t: 'attach', files });
  }

  /** Opens (or reveals) the chat to the right of the active editor. */
  async open(): Promise<void> {
    if (this.panel) {
      this.panel.reveal(undefined, false);
      return;
    }
    const panel = vscode.window.createWebviewPanel(VIEW_TYPE, 'Rift', { viewColumn: vscode.ViewColumn.Beside, preserveFocus: false }, {
      enableScripts: true,
      retainContextWhenHidden: true,
      localResourceRoots: [vscode.Uri.joinPath(this.ctx.extensionUri, 'dist')],
    });
    this.adopt(panel);
  }

  adopt(panel: vscode.WebviewPanel): void {
    this.panel = panel;
    this.fileIcons.reset(); // a new webview needs the theme's fonts again
    const dist = vscode.Uri.joinPath(this.ctx.extensionUri, 'dist');
    panel.iconPath = vscode.Uri.joinPath(this.ctx.extensionUri, 'media', 'rift.svg');
    panel.webview.options = { enableScripts: true, localResourceRoots: [dist] };
    const nonce = randomBytes(16).toString('base64');
    const css = panel.webview.asWebviewUri(vscode.Uri.joinPath(dist, 'style.css'));
    const js = panel.webview.asWebviewUri(vscode.Uri.joinPath(dist, 'webview.js'));
    panel.webview.html = `<!doctype html>
<html lang="en"><head><meta charset="utf-8">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src ${panel.webview.cspSource} data:; font-src ${panel.webview.cspSource} data:; style-src ${panel.webview.cspSource}; script-src 'nonce-${nonce}';">
<meta name="viewport" content="width=device-width, initial-scale=1">
<link rel="stylesheet" href="${css}"></head>
<body><div id="app"></div><script nonce="${nonce}" src="${js}"></script></body></html>`;
    panel.webview.onDidReceiveMessage((m: FromView) => this.onMessage(m));
    panel.onDidChangeViewState(() => panel.visible && this.sendInit());
    panel.onDidDispose(() => {
      if (this.panel === panel) this.panel = undefined;
    });
  }

  private async onMessage(m: FromView): Promise<void> {
    switch (m.t) {
      case 'ready':
        this.sendInit();
        this.sendEditor();
        return;
      case 'rpc':
        try {
          const result = await this.client.call(m.method, m.params ?? {}, m.method === 'session.send' ? 30_000 : 120_000);
          this.post({ t: 'rpcResult', id: m.id, result });
        } catch (e) {
          const err = e instanceof RpcError ? { code: e.code, message: e.message, data: e.data } : { code: 'ERROR', message: (e as Error).message };
          this.post({ t: 'rpcResult', id: m.id, error: err });
        }
        return;
      case 'copy':
        await vscode.env.clipboard.writeText(m.text);
        return;
      case 'openPlan': {
        // The plan as a rendered Markdown preview in its own editor tab, easier to read than the card.
        if (typeof m.markdown !== 'string') return;
        const doc = await vscode.workspace.openTextDocument({ language: 'markdown', content: m.markdown });
        await vscode.commands.executeCommand('markdown.showPreview', doc.uri).then(undefined, () => vscode.window.showTextDocument(doc, { preview: true }));
        return;
      }
      case 'command':
        // Only the setup / reconnect actions the panel offers (Claude setup screen, offline banner).
        if (VIEW_COMMANDS.has(m.id)) await vscode.commands.executeCommand(m.id);
        return;
      case 'openFile': {
        const uri = this.resolve(m.path);
        if (uri) await this.openUri(uri, m.path);
        return;
      }
      case 'openFileRef':
        await this.openFileRef(m.ref);
        return;
      case 'openChange': {
        const uri = this.resolve(m.path);
        if (!uri) return;
        // Built-in git diff against HEAD; falls back to opening the file.
        await vscode.commands.executeCommand('git.openChange', uri).then(undefined, () => vscode.window.showTextDocument(uri));
        return;
      }
      case 'pickFiles': {
        const project = this.project();
        const uris = await vscode.window.showOpenDialog({
          canSelectMany: true,
          canSelectFiles: true,
          canSelectFolders: true,
          defaultUri: project ? vscode.Uri.file(project) : undefined,
          openLabel: 'Attach',
        });
        if (uris?.length) await this.attachUris(uris);
        return;
      }
      case 'openAttachment':
        await this.openAttachment(m).catch((e: Error) => vscode.window.showErrorMessage(`Could not open ${m.name}: ${e.message}`));
        return;
      case 'notify':
        if (m.level === 'error') void vscode.window.showErrorMessage(m.text);
        else void vscode.window.showInformationMessage(m.text);
        return;
      case 'fileIcons':
        if (Array.isArray(m.names)) this.post({ t: 'fileIcons', ...(await this.fileIcons.resolve(m.names)) });
        return;
      case 'openExternal':
        if (/^(?:https?|mailto):/i.test(m.url)) {
          await vscode.env.openExternal(vscode.Uri.parse(m.url));
        }
        return;
    }
  }

  /**
   * A text file or PDF sent from the phone: written to a temp folder, then text opens in an editor
   * tab and PDFs in the system viewer (VS Code has none built in).
   */
  private async openAttachment(m: { session: string; ref: string; name: string; kind: string }): Promise<void> {
    if (!/^[0-9a-f]{8,64}$/.test(m.ref)) throw new Error('bad reference');
    const r = (await this.client.call('session.attachment', { id: m.session, ref: m.ref })) as { name: string; data: string };
    const name = basename(String(r.name || m.name)).replace(/[\u0000-\u001f:\\/]/g, '_') || 'attachment';
    const dir = join(tmpdir(), 'rift-attachments', m.ref);
    await mkdir(dir, { recursive: true });
    const file = join(dir, name);
    await writeFile(file, Buffer.from(r.data, 'base64'));
    const uri = vscode.Uri.file(file);
    if (m.kind === 'pdf') await vscode.env.openExternal(uri);
    else await vscode.commands.executeCommand('vscode.open', uri, { preview: true });
  }

  /**
   * A file name from Claude's text (`main.dart`, `app/lib/x.ts:12`, `a.ts#L3`): a path opens
   * directly; a bare name is found in the workspace (a picker if several match). Opens at the line.
   */
  private async openFileRef(ref: string): Promise<void> {
    const { path, line } = parseFileRef(ref);
    let uri: vscode.Uri | undefined;
    if (path.includes('/') || path.includes('\\')) {
      uri = this.resolve(path);
    } else {
      const project = this.project();
      const base = project ? vscode.Uri.file(project) : undefined;
      const glob = base ? new vscode.RelativePattern(base, `**/${path}`) : `**/${path}`;
      const hits = await vscode.workspace.findFiles(glob, '**/{node_modules,.git,build,dist,.dart_tool,Pods}/**', 50);
      if (hits.length === 0) return void vscode.window.showInformationMessage(`${path} is not in this project.`);
      if (hits.length === 1) uri = hits[0];
      else {
        const pick = await vscode.window.showQuickPick(
          hits.map((u) => ({ label: vscode.workspace.asRelativePath(u), uri: u })).sort((a, b) => a.label.localeCompare(b.label)),
          { placeHolder: `Open which ${path}?` },
        );
        uri = pick?.uri;
      }
    }
    if (uri) await this.openUri(uri, path, line);
  }

  /** Opens a file with whatever viewer VS Code has for it (text, images…). */
  private async openUri(uri: vscode.Uri, path: string, line = 0): Promise<void> {
    const pos = line > 0 ? new vscode.Position(line - 1, 0) : undefined;
    try {
      await vscode.workspace.fs.stat(uri); // vscode.open shows an empty error tab for a missing file
      if (EXTERNAL.has(extname(uri.fsPath).toLowerCase())) await vscode.env.openExternal(uri);
      else await vscode.commands.executeCommand('vscode.open', uri, { preview: true, selection: pos ? new vscode.Range(pos, pos) : undefined });
    } catch {
      void vscode.window.showInformationMessage(`Couldn't open ${path}. It may have been moved or deleted.`);
    }
  }

  private resolve(p: string): vscode.Uri | undefined {
    const project = this.project();
    if (!p) return undefined;
    if (p.startsWith('~/')) return vscode.Uri.file(join(homedir(), p.slice(2)));
    if (isAbsolute(p)) return vscode.Uri.file(p);
    return project ? vscode.Uri.file(join(project, p)) : undefined;
  }

  /** Native quick pick over the folder's full Claude Code history (shared with the phone). */
  async pickSession(): Promise<void> {
    await this.open();
    const project = this.project();
    if (!project) return void vscode.window.showWarningMessage('Open a folder to use Rift.');
    let list: any[];
    try {
      list = await this.client.call('session.list', { project });
    } catch (e) {
      return void vscode.window.showErrorMessage(`Rift: couldn't load sessions. ${this.client.state === 'connected' ? (e as Error).message : 'Rift isn\'t connected — make sure the Rift desktop app is running and its setup is complete.'}`);
    }
    const ago = (ms: number) => {
      const m = Math.round((Date.now() - ms) / 60000);
      return m < 1 ? 'just now' : m < 60 ? `${m}m` : m < 1440 ? `${Math.round(m / 60)}h` : `${Math.round(m / 1440)}d`;
    };
    const items = [
      { label: '$(add) New session', id: 'new' } as any,
      { label: '', kind: vscode.QuickPickItemKind.Separator },
      ...list.map((s) => ({
        label: `${s.origin === 'desk' ? '$(device-desktop)' : '$(device-mobile)'} ${s.title ?? 'Untitled'}`,
        description: `${ago(s.updatedAt)}${s.state === 'running' || s.state === 'waiting' ? ' · running' : ''}`,
        session: s,
      })),
    ];
    const pick: any = await vscode.window.showQuickPick(items, { placeHolder: 'Claude Code sessions in this folder (shared with your phone)', matchOnDescription: true });
    if (!pick) return;
    if (pick.id === 'new') this.post({ t: 'action', name: 'newSession' });
    else this.post({ t: 'action', name: 'openSession', session: pick.session });
  }
}
