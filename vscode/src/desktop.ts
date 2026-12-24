import * as vscode from 'vscode';
import { execFile } from 'node:child_process';
import { existsSync } from 'node:fs';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { adminRequest } from './client';

/**
 * The Rift desktop app installs, sets up and runs the agent. The extension is a chat client: when
 * the agent isn't running it sends the user to the desktop app, and it lets the agent open the
 * folders that are open in VS Code.
 */

const SETUP_URL = 'https://www.riftassistant.com/setup';

/** Where the desktop app's installers put it. */
function desktopApp(): string | undefined {
  const candidates =
    process.platform === 'darwin'
      ? ['/Applications/Rift.app', join(homedir(), 'Applications', 'Rift.app')]
      : process.platform === 'win32'
        ? // RiftDesktop.exe since the rename in desktop/electron-builder.yml; Rift.exe before it.
          ['RiftDesktop.exe', 'Rift.exe'].map((exe) => join(process.env.LOCALAPPDATA ?? join(homedir(), 'AppData', 'Local'), 'Programs', 'Rift', exe))
        : [];
  return candidates.find((p) => existsSync(p));
}

export async function openDesktop(): Promise<void> {
  const app = desktopApp();
  if (!app) {
    const get = 'Get Rift Desktop';
    const picked = await vscode.window.showInformationMessage('Install the Rift desktop app on this computer. It sets up the Rift agent and connects your phone; then reconnect here.', get);
    if (picked === get) await vscode.env.openExternal(vscode.Uri.parse(SETUP_URL));
    return;
  }
  if (process.platform === 'darwin') execFile('/usr/bin/open', ['-a', app], () => undefined);
  else execFile(app, [], { windowsHide: false }, () => undefined).unref();
}

/** Lets the agent open the folders that are open in VS Code (it only opens projects in allowed folders). */
export async function allowWorkspace(): Promise<void> {
  for (const f of vscode.workspace.workspaceFolders ?? []) {
    if (f.uri.scheme !== 'file') continue;
    await adminRequest('/roots/add', { path: f.uri.fsPath }).catch(() => undefined);
  }
}

function terminal(name: string, text: string, run: boolean): void {
  const t = vscode.window.createTerminal({ name });
  t.show();
  // Install commands are typed but not run: the user reads them and presses Enter.
  t.sendText(text, run);
}

/** Helpers for the chat's "set up Claude" screen. */
export function registerClaudeSetup(ctx: vscode.ExtensionContext): void {
  ctx.subscriptions.push(
    vscode.commands.registerCommand('rift.setup.installClaude', () => {
      const cmd = process.platform === 'win32' ? 'irm https://claude.ai/install.ps1 | iex' : 'curl -fsSL https://claude.ai/install.sh | bash';
      terminal('Install Claude Code', cmd, false);
      vscode.window.showInformationMessage('Press Enter in the terminal to install Claude Code, then click "Sign in".');
    }),
    vscode.commands.registerCommand('rift.setup.claudeLogin', () => {
      terminal('Claude Code', 'claude', true);
      vscode.window.showInformationMessage('In the Claude Code terminal, type /login and sign in with your Claude subscription (not an API key).');
    }),
    vscode.commands.registerCommand('rift.openDesktop', () => openDesktop()),
  );
}
