import * as vscode from 'vscode';
import { join } from 'node:path';
import { randomBytes } from 'node:crypto';
import { RiftClient, RpcError } from './client';

const TOKEN_KEY = 'rift.deviceToken';

/** Messages from the webview. */
type FromView =
  | { t: 'ready' }
  | { t: 'rpc'; id: number; method: string; params?: Record<string, unknown> }
  | { t: 'openFile'; path: string }
  | { t: 'openChange'; path: string }
  | { t: 'notify'; level: 'info' | 'error'; text: string };

export function activate(ctx: vscode.ExtensionContext): void {
  const client = new RiftClient({
    get: async () => ctx.secrets.get(TOKEN_KEY),
    set: async (t) => ctx.secrets.store(TOKEN_KEY, t),
    clear: async () => ctx.secrets.delete(TOKEN_KEY),
  });
  const view = new ChatView(ctx, client);
  ctx.subscriptions.push(
    vscode.window.registerWebviewViewProvider('rift.chat', view, { webviewOptions: { retainContextWhenHidden: true } }),
    vscode.commands.registerCommand('rift.newSession', () => view.post({ t: 'action', name: 'newSession' })),
    vscode.commands.registerCommand('rift.pickSession', () => view.pickSession()),
    vscode.commands.registerCommand('rift.reconnect', () => client.reconnectNow()),
    vscode.commands.registerCommand('rift.repair', async () => {
      await ctx.secrets.delete(TOKEN_KEY);
      client.reconnectNow();
    }),
    vscode.workspace.onDidChangeWorkspaceFolders(() => view.sendInit()),
    { dispose: () => client.dispose() },
  );
  client.start();
}

export function deactivate(): void {}

class ChatView implements vscode.WebviewViewProvider {
  private view?: vscode.WebviewView;

  constructor(private ctx: vscode.ExtensionContext, private client: RiftClient) {
    client.on('state', () => this.sendInit());
    client.on('event', (ev) => this.post({ t: 'event', ev }));
  }

  /** The project is the (first) workspace folder; the agent checks it is inside its allowed roots. */
  private project(): string | undefined {
    return vscode.workspace.workspaceFolders?.[0]?.uri.fsPath;
  }

  post(msg: unknown): void {
    void this.view?.webview.postMessage(msg);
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

  resolveWebviewView(view: vscode.WebviewView): void {
    this.view = view;
    const dist = vscode.Uri.joinPath(this.ctx.extensionUri, 'dist');
    view.webview.options = { enableScripts: true, localResourceRoots: [dist] };
    const nonce = randomBytes(16).toString('base64');
    const css = view.webview.asWebviewUri(vscode.Uri.joinPath(dist, 'style.css'));
    const js = view.webview.asWebviewUri(vscode.Uri.joinPath(dist, 'webview.js'));
    view.webview.html = `<!doctype html>
<html lang="en"><head><meta charset="utf-8">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src ${view.webview.cspSource} data:; style-src ${view.webview.cspSource}; script-src 'nonce-${nonce}';">
<meta name="viewport" content="width=device-width, initial-scale=1">
<link rel="stylesheet" href="${css}"></head>
<body><div id="app"></div><script nonce="${nonce}" src="${js}"></script></body></html>`;
    view.webview.onDidReceiveMessage((m: FromView) => this.onMessage(m));
    view.onDidChangeVisibility(() => view.visible && this.sendInit());
  }

  private async onMessage(m: FromView): Promise<void> {
    switch (m.t) {
      case 'ready':
        this.sendInit();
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
      case 'openFile': {
        const uri = this.resolve(m.path);
        if (uri) await vscode.window.showTextDocument(uri, { preview: true });
        return;
      }
      case 'openChange': {
        const uri = this.resolve(m.path);
        if (!uri) return;
        // Built-in git diff against HEAD; falls back to opening the file.
        await vscode.commands.executeCommand('git.openChange', uri).then(undefined, () => vscode.window.showTextDocument(uri));
        return;
      }
      case 'notify':
        if (m.level === 'error') void vscode.window.showErrorMessage(m.text);
        else void vscode.window.showInformationMessage(m.text);
        return;
    }
  }

  private resolve(p: string): vscode.Uri | undefined {
    const project = this.project();
    if (!p) return undefined;
    if (p.startsWith('/')) return vscode.Uri.file(p);
    return project ? vscode.Uri.file(join(project, p)) : undefined;
  }

  /** Native quick pick over the folder's full Claude Code history (shared with the phone). */
  async pickSession(): Promise<void> {
    const project = this.project();
    if (!project) return void vscode.window.showWarningMessage('Open a folder to use Rift.');
    let list: any[];
    try {
      list = await this.client.call('session.list', { project });
    } catch (e) {
      return void vscode.window.showErrorMessage(`Rift: ${(e as Error).message}`);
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
    const pick: any = await vscode.window.showQuickPick(items, { placeHolder: 'Claude Code sessions in this folder (shared with your iPhone)', matchOnDescription: true });
    if (!pick) return;
    if (pick.id === 'new') this.post({ t: 'action', name: 'newSession' });
    else this.post({ t: 'action', name: 'openSession', session: pick.session });
  }
}
