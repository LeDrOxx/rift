import * as vscode from 'vscode';
import qrcode from 'qrcode-generator';
import { adminRequest } from './client';
import { AgentInstaller, health, type SetupStep } from './install';

const WALKTHROUGH = 'rift-local.rift#rift.getStarted';
const POLL_MS = 8000;
const TAILSCALE_PHONE = 'https://tailscale.com/download';

/** Walkthrough step → the `rift setup` checks that must all be `ok` (optional ones count as done). */
const STEP_CHECKS: Record<string, string[]> = {
  agent: ['agent'],
  git: ['git'],
  claude: ['claude.installed', 'claude.login'],
  tailscale: ['tailscale.installed', 'tailscale.running', 'tailscale.serve', 'https'],
  tools: ['ffmpeg', 'browser', 'android'],
};

/**
 * First-run setup: installs the bundled agent, keeps the "Get started with Rift" walkthrough's
 * checkmarks in sync with `rift setup --json`, and shows the phone pairing page.
 */
export class Setup {
  readonly installer: AgentInstaller;
  private steps = new Map<string, SetupStep>();
  private timer?: NodeJS.Timeout;
  private inflight?: Promise<SetupStep[]>;
  private accountOk = false;
  private pairPanel?: vscode.WebviewPanel;
  private out: vscode.OutputChannel;
  private _onAgentReady = new vscode.EventEmitter<void>();
  readonly onAgentReady = this._onAgentReady.event;

  constructor(private ctx: vscode.ExtensionContext) {
    this.installer = new AgentInstaller(ctx.extensionPath);
    this.out = vscode.window.createOutputChannel('Rift');
    const cmd = (id: string, fn: (...a: any[]) => unknown) => vscode.commands.registerCommand(id, fn);
    ctx.subscriptions.push(
      this.out,
      this._onAgentReady,
      cmd('rift.setup', () => this.openWalkthrough()),
      cmd('rift.installAgent', () => this.install(true)),
      cmd('rift.uninstallAgent', () => this.uninstall()),
      cmd('rift.showAgentLog', () => this.showLog()),
      cmd('rift.runDoctor', () => this.doctor()),
      cmd('rift.pairPhone', () => this.showPairing()),
      cmd('rift.setup.installClaude', () => this.installClaude()),
      cmd('rift.setup.claudeLogin', () => this.claudeLogin()),
      cmd('rift.setup.openTailscale', () => this.openTailscale()),
      cmd('rift.setup.enableServe', () => this.enableServe()),
      cmd('rift.setup.installFfmpeg', () => this.installFfmpeg()),
      cmd('rift.setup.refresh', () => this.refresh()),
      vscode.workspace.onDidChangeWorkspaceFolders(() => void this.allowWorkspace()),
      { dispose: () => clearTimeout(this.timer) },
    );
    void vscode.commands.executeCommand('setContext', 'rift.bundled', this.installer.bundled);
  }

  /**
   * On activation: check what's already set up (so done steps are ticked right away), install or
   * upgrade the agent (Claude Code is optional: without it the phone still gets devices and
   * previews, and chat asks for it), open the walkthrough
   * the first time, start polling.
   */
  async start(): Promise<void> {
    // Open "Get started" on first install and again after each extension update (new steps,
    // changed wording), once per version.
    const version = String(this.ctx.extension.packageJSON.version ?? '');
    if (this.installer.bundled && this.ctx.globalState.get('rift.walkthroughShown') !== version) {
      await this.ctx.globalState.update('rift.walkthroughShown', version);
      this.openWalkthrough();
    }
    await this.refresh();
    void this.autoInstall();
    this.poll();
  }

  private autoInstalled = false;

  /** Installs the agent on its own once. */
  private async autoInstall(): Promise<void> {
    if (this.autoInstalled || !this.installer.bundled) return;
    this.autoInstalled = true;
    await this.install(false);
  }

  openWalkthrough(): void {
    void vscode.commands.executeCommand('workbench.action.openWalkthrough', WALKTHROUGH, false);
  }

  private async install(userAsked: boolean): Promise<void> {
    try {
      // A fresh install copies the runtime and waits for the agent to answer: show that it's working.
      let r = await (userAsked || !(await health()).ok
        ? vscode.window.withProgress({ location: vscode.ProgressLocation.Notification, title: 'Installing the Rift agent…' }, () => this.installer.ensure())
        : this.installer.ensure());
      if (r === 'outdated') {
        const pick = await vscode.window.showInformationMessage(
          'A newer Rift agent came with this extension. Restart the agent to update? Running Claude turns will stop.',
          'Update now',
          'Later',
        );
        if (pick !== 'Update now') return;
        r = await vscode.window.withProgress({ location: vscode.ProgressLocation.Notification, title: 'Updating the Rift agent…' }, () => this.installer.ensure({ upgrade: true }));
      } else if (r === 'dev') {
        if (userAsked) vscode.window.showInformationMessage('This is a development build without a bundled agent. Run scripts/setup.sh from the Rift checkout.');
        return;
      } else if (r === 'running' && userAsked) {
        vscode.window.showInformationMessage('The Rift agent is installed and running.');
      }
      if (r === 'installed' && userAsked) vscode.window.showInformationMessage('The Rift agent is installed and running.');
      if (r === 'installed' || r === 'running') {
        this._onAgentReady.fire();
        await this.allowWorkspace();
      }
    } catch (e) {
      this.out.appendLine(`[install] ${(e as Error).message}`);
      // The agent's own last words say why it didn't start; put them in the notification.
      const last = (await this.installer.readLog(20)).split('\n').map((l) => l.trim()).filter(Boolean).pop();
      if (last) this.out.appendLine(`[agent log] ${last}`);
      const msg = last ? `${(e as Error).message} Last log line: ${last.slice(0, 300)}` : `${(e as Error).message} (The agent's log is empty: it never started.)`;
      // Not awaited: an open notification must not hold up the checks below.
      void vscode.window.showErrorMessage(`Rift: ${msg}`, 'Show Log', 'Retry').then((pick) => {
        if (pick === 'Show Log') this.showLog();
        if (pick === 'Retry') void this.install(true);
      });
    }
    await this.refresh();
  }

  /** Lets the agent open the folders that are open in VS Code (it only opens projects in allowed folders). */
  private async allowWorkspace(): Promise<void> {
    for (const f of vscode.workspace.workspaceFolders ?? []) {
      if (f.uri.scheme !== 'file') continue;
      await adminRequest('/roots/add', { path: f.uri.fsPath }).catch(() => undefined);
    }
  }

  private poll(): void {
    clearTimeout(this.timer);
    this.timer = setTimeout(async () => {
      await this.refresh();
      void this.autoInstall();
      // Keep checking until everything required is done; afterwards only when asked.
      if (!this.requiredDone()) this.poll();
    }, POLL_MS);
  }

  /** Claude Code (and Git for Windows, which only Claude Code needs) is optional: it enables chat. */
  private requiredDone(): boolean {
    return ['agent', 'tailscale'].every((s) => this.stepDone(s));
  }

  private stepDone(step: string): boolean {
    return STEP_CHECKS[step].every((c) => {
      const s = this.steps.get(c);
      return !!s && (s.status === 'ok' || s.status === 'optional');
    });
  }

  /** Re-runs `rift setup` and updates the walkthrough checkmarks. */
  async refresh(fix: boolean | 'reset-serve' = false): Promise<SetupStep[]> {
    if (!(this.installer.bundled || process.env.RIFT_AGENT_DIR)) return [...this.steps.values()];
    // One `rift setup` at a time. A plain check can share the running one; a fix (a button click)
    // waits for it and then runs its own, or the click would be dropped while a poll is running.
    while (this.inflight) {
      const steps = await this.inflight;
      if (!fix) return steps;
    }
    this.inflight = this.runSetup(fix).finally(() => (this.inflight = undefined));
    return this.inflight;
  }

  private async runSetup(fix: boolean | 'reset-serve'): Promise<SetupStep[]> {
    try {
      // Reading the account starts Claude Code once (no tokens); skip it after it succeeded.
      const steps = await this.installer.setup(fix, this.accountOk);
      for (const s of steps) {
        if (s.step === 'claude.login' && s.status === 'skipped' && this.accountOk) continue;
        this.steps.set(s.step, s);
      }
      if (this.steps.get('claude.login')?.status === 'ok') this.accountOk = true;
      if (!this.steps.has('agent')) this.steps.set('agent', { step: 'agent', status: (await health()).ok ? 'ok' : 'action', message: '' });
      for (const step of Object.keys(STEP_CHECKS)) {
        await vscode.commands.executeCommand('setContext', `rift.step.${step}`, this.stepDone(step));
      }
      return steps;
    } catch (e) {
      this.out.appendLine(`[setup] ${(e as Error).message}`);
      return [];
    }
  }

  private url(step: string): string | undefined {
    return this.steps.get(step)?.url;
  }

  private terminal(name: string, text: string, run: boolean): void {
    const t = vscode.window.createTerminal({ name });
    t.show();
    // Install commands are typed but not run: the user reads them and presses Enter.
    t.sendText(text, run);
  }

  private installClaude(): void {
    const cmd =
      process.platform === 'win32' ? 'irm https://claude.ai/install.ps1 | iex' : 'curl -fsSL https://claude.ai/install.sh | bash';
    this.terminal('Install Claude Code', cmd, false);
    vscode.window.showInformationMessage('Press Enter in the terminal to install Claude Code, then click "Sign in".');
    this.poll();
  }

  private claudeLogin(): void {
    this.terminal('Claude Code', 'claude', true);
    vscode.window.showInformationMessage('In the Claude Code terminal, type /login and sign in with your Claude subscription (not an API key).');
    this.poll();
  }

  private openTailscale(): void {
    const s = this.steps.get('tailscale.installed');
    const download = s?.status === 'ok' ? undefined : (s?.url ?? 'https://tailscale.com/download');
    if (download) void vscode.env.openExternal(vscode.Uri.parse(download));
    else vscode.window.showInformationMessage('Open the Tailscale app and sign in. Use the same account on your phone.');
    this.poll();
  }

  private async enableServe(): Promise<void> {
    const turnOn = (fix: true | 'reset-serve') =>
      vscode.window.withProgress({ location: vscode.ProgressLocation.Notification, title: 'Turning on secure access (tailscale serve)…' }, () => this.refresh(fix));
    await turnOn(true);
    // Serve already set up for something else (an earlier attempt, another app): resetting clears
    // all of it, so ask first.
    if ([this.steps.get('tailscale.serve'), this.steps.get('https')].some((s) => s?.code === 'serve-conflict')) {
      const pick = await vscode.window.showWarningMessage(
        'Tailscale Serve on this computer is set up for something else. Reset it so your phone reaches Rift? Anything else this computer shares through Tailscale Serve stops.',
        { modal: true },
        'Reset and Turn On',
      );
      if (pick !== 'Reset and Turn On') return;
      await turnOn('reset-serve');
    }
    const serve = this.steps.get('tailscale.serve');
    if (serve?.status === 'ok') {
      const https = this.steps.get('https');
      if (https?.status === 'ok') vscode.window.showInformationMessage('Secure access is on. Your phone can reach this computer.');
      else vscode.window.showInformationMessage(https?.message ?? 'Secure access is on. Waiting for HTTPS…', ...(https?.url ? ['Open Tailscale Admin'] : [])).then((p) => {
        if (p && https?.url) void vscode.env.openExternal(vscode.Uri.parse(https.url));
      });
    } else if (serve?.url) {
      const p = await vscode.window.showWarningMessage(serve.message, 'Open Approval Page');
      if (p) void vscode.env.openExternal(vscode.Uri.parse(serve.url));
    } else if (serve) {
      vscode.window.showWarningMessage(serve.message);
    }
    this.poll();
  }

  private installFfmpeg(): void {
    const cmd =
      process.platform === 'win32' ? 'winget install --id Gyan.FFmpeg -e' : process.platform === 'darwin' ? 'brew install ffmpeg' : 'sudo apt install ffmpeg';
    this.terminal('Install ffmpeg', cmd, false);
    vscode.window.showInformationMessage('Press Enter in the terminal to install ffmpeg. Restart the Rift agent afterwards (Rift: Install or Update Agent).');
  }

  private async uninstall(): Promise<void> {
    const ok = await vscode.window.showWarningMessage('Remove the Rift agent from this computer? Your pairings and settings in ~/.rift are kept.', { modal: true }, 'Remove');
    if (ok !== 'Remove') return;
    await this.installer.uninstall();
    vscode.window.showInformationMessage('The Rift agent was removed. Uninstall the extension too if you no longer need it.');
  }

  private async showLog(): Promise<void> {
    this.out.clear();
    this.out.appendLine(await this.installer.readLog());
    this.out.show();
  }

  private async doctor(): Promise<void> {
    this.out.show();
    this.out.appendLine('--- rift setup ---');
    for (const s of await this.refresh()) this.out.appendLine(`${s.status.padEnd(8)} ${s.step.padEnd(20)} ${s.message}${s.url ? `  ${s.url}` : ''}`);
  }

  // ---- phone pairing ---------------------------------------------------------------------------

  async showPairing(): Promise<void> {
    if (this.pairPanel) return this.pairPanel.reveal();
    const panel = vscode.window.createWebviewPanel('rift.pair', 'Rift: Connect your phone', vscode.ViewColumn.Active, { enableScripts: true });
    this.pairPanel = panel;
    const known = new Set<string>();
    const devices = async () => (await adminRequest<Array<{ id: string; name: string; revoked: number }>>('/devices').catch(() => [])).filter((d) => !d.revoked && !d.name.startsWith('VS Code'));
    for (const d of await devices()) known.add(d.id);

    const render = async () => {
      let pair: { url: string; host: string } | undefined;
      let error: string | undefined;
      try {
        pair = await adminRequest('/pair-link');
      } catch (e) {
        error = (e as Error).message;
      }
      panel.webview.html = pairHtml(pair, error);
    };
    await render();
    const refresh = setInterval(render, 4.5 * 60_000);
    const watch = setInterval(async () => {
      const added = (await devices()).find((d) => !known.has(d.id));
      if (!added) return;
      known.add(added.id);
      await vscode.commands.executeCommand('setContext', 'rift.step.phone', true);
      panel.webview.html = pairedHtml(added.name);
    }, 2000);
    panel.webview.onDidReceiveMessage((m) => {
      if (m?.t === 'refresh') void render();
    });
    panel.onDidDispose(() => {
      clearInterval(refresh);
      clearInterval(watch);
      this.pairPanel = undefined;
    });
  }
}

function qrSvg(text: string): string {
  const qr = qrcode(0, 'M');
  qr.addData(text);
  qr.make();
  return qr.createSvgTag({ cellSize: 5, margin: 2, scalable: true });
}

const STYLE = `
  body { font-family: var(--vscode-font-family); color: var(--vscode-foreground); padding: 16px 24px; max-width: 820px; }
  h1 { font-size: 1.4em; font-weight: 600; }
  .row { display: flex; gap: 32px; flex-wrap: wrap; margin-top: 8px; }
  .card { flex: 1 1 300px; }
  .qr { background: #fff; padding: 10px; border-radius: 8px; width: 240px; height: 240px; }
  .qr svg { width: 100%; height: 100%; }
  ol { line-height: 1.7; padding-left: 20px; }
  .muted { opacity: 0.75; font-size: 0.92em; }
  .err { color: var(--vscode-errorForeground); }
  button { background: var(--vscode-button-background); color: var(--vscode-button-foreground); border: 0; padding: 6px 14px; border-radius: 3px; cursor: pointer; }
  code { font-family: var(--vscode-editor-font-family); }
`;

function pairHtml(pair: { url: string; host: string } | undefined, error?: string): string {
  return `<!DOCTYPE html><html><head><meta charset="utf-8">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; img-src data:;">
<style>${STYLE}</style></head><body>
<h1>Connect your phone</h1>
<div class="row">
  <div class="card">
    <h3>1. Tailscale on your phone</h3>
    <div class="qr">${qrSvg(TAILSCALE_PHONE)}</div>
    <ol>
      <li>Scan this to install <b>Tailscale</b> (Google Play or App Store).</li>
      <li>Sign in with the <b>same Tailscale account</b> as this computer.</li>
      <li>Turn the VPN on.</li>
    </ol>
  </div>
  <div class="card">
    <h3>2. Pair the Rift app</h3>
    ${
      pair
        ? `<div class="qr">${qrSvg(pair.url)}</div>
    <ol>
      <li>Open the <b>Rift</b> app and scan this code.</li>
      <li>It connects to <code>${escapeHtml(pair.host)}</code>.</li>
    </ol>
    <p class="muted">The code works once and expires after 5 minutes. It refreshes on its own.</p>`
        : `<p class="err">${escapeHtml(error ?? 'Not ready yet.')}</p>
    <p class="muted">Finish the Tailscale step in the "Get started with Rift" walkthrough first.</p>`
    }
    <button onclick="acquireVsCodeApi().postMessage({t:'refresh'})">New code</button>
  </div>
</div>
<p class="muted">Keep this computer awake while you use Rift from your phone.</p>
</body></html>`;
}

function pairedHtml(name: string): string {
  return `<!DOCTYPE html><html><head><meta charset="utf-8">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline';">
<style>${STYLE}</style></head><body>
<h1>✓ Paired</h1>
<p><b>${escapeHtml(name)}</b> is connected to this computer. Open a project in the Rift app to start.</p>
<p class="muted">Sessions are shared live: what you start here shows up on the phone and the other way round.</p>
</body></html>`;
}

function escapeHtml(s: string): string {
  return s.replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c]!);
}
