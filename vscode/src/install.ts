import { execFile, spawn } from 'node:child_process';
import { appendFile, cp, mkdir, readFile, rm, writeFile } from 'node:fs/promises';
import { existsSync, readFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { adminRequest, agentPort, RIFT_DIR } from './client';

/**
 * Installs the agent that ships inside a packaged (platform-specific) extension:
 *   <extension>/runtime/node/…   Node.js for this platform
 *   <extension>/runtime/agent/…  agent dist + production node_modules + vendor/
 * It is copied to ~/.rift/runtime/<version> (so VS Code updating or removing the extension doesn't
 * pull it from under a running agent) and registered as a per-user background service that starts
 * at login: a Scheduled Task on Windows, a LaunchAgent on macOS, a systemd user unit on Linux.
 *
 * Every subprocess runs through execFile with an argument array.
 */

/** Scheduled Task name used by earlier builds (removed on install). */
const TASK = 'RiftAgent';
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));
const RUN_KEY = 'HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Run';
const RUN_VALUE = 'RiftAgent';
const LABEL = 'com.rift.agent';
const UNIT = 'rift-agent.service';

export interface Health {
  ok: boolean;
  version?: string;
}

export interface SetupStep {
  step: string;
  status: 'ok' | 'action' | 'waiting' | 'optional' | 'skipped';
  message: string;
  url?: string;
  code?: string;
}

function exec(file: string, args: string[], timeout = 30_000): Promise<{ code: number; stdout: string; stderr: string }> {
  return new Promise((resolve) => {
    execFile(file, args, { timeout, windowsHide: true, maxBuffer: 8 * 1024 * 1024 }, (err, stdout, stderr) => {
      resolve({ code: err ? Number((err as any).code ?? 1) || 1 : 0, stdout: String(stdout), stderr: String(stderr) });
    });
  });
}

export async function health(): Promise<Health> {
  try {
    const r = await fetch(`http://127.0.0.1:${agentPort()}/healthz`, { signal: AbortSignal.timeout(2500) });
    return (await r.json()) as Health;
  } catch {
    return { ok: false };
  }
}

/** a < b for dotted versions. */
export function olderThan(a: string, b: string): boolean {
  const pa = a.split('.').map(Number);
  const pb = b.split('.').map(Number);
  for (let i = 0; i < Math.max(pa.length, pb.length); i++) {
    const x = pa[i] ?? 0;
    const y = pb[i] ?? 0;
    if (x !== y) return x < y;
  }
  return false;
}

export class AgentInstaller {
  constructor(private extensionPath: string) {}

  private get bundle(): string {
    return join(this.extensionPath, 'runtime');
  }

  /** False in a development build (the agent is then run from the checkout via scripts/setup.sh). */
  get bundled(): boolean {
    return existsSync(join(this.bundle, 'agent', 'package.json'));
  }

  get bundledVersion(): string | undefined {
    try {
      return JSON.parse(readFileSync(join(this.bundle, 'agent', 'package.json'), 'utf8')).version;
    } catch {
      return undefined;
    }
  }

  private installDir(version: string): string {
    return join(RIFT_DIR, 'runtime', version);
  }

  /** Node and cli.js inside an installed runtime. */
  paths(version = this.bundledVersion!): { node: string; cli: string; dir: string } {
    const dir = this.installDir(version);
    const node = process.platform === 'win32' ? join(dir, 'node', 'node.exe') : join(dir, 'node', 'bin', 'node');
    return { node, cli: join(dir, 'agent', 'dist', 'cli.js'), dir };
  }

  /** Runs the installed CLI (`setup --json`, `pair`, …). `RIFT_AGENT_DIR` points at a checkout's agent/ for development. */
  cli(args: string[], timeout = 90_000): Promise<{ code: number; stdout: string; stderr: string }> {
    const dev = process.env.RIFT_AGENT_DIR;
    if (dev) return exec('node', [join(dev, 'dist', 'cli.js'), ...args], timeout);
    let { node, cli } = this.paths();
    // Before the first install (it waits for Claude Code) run the copy inside the extension.
    if (!existsSync(cli) && this.bundled) {
      node = process.platform === 'win32' ? join(this.bundle, 'node', 'node.exe') : join(this.bundle, 'node', 'bin', 'node');
      cli = join(this.bundle, 'agent', 'dist', 'cli.js');
    }
    return exec(node, [cli, ...args], timeout);
  }

  async setup(fix: boolean | 'reset-serve', skipAccount = false): Promise<SetupStep[]> {
    const fixArgs = fix === 'reset-serve' ? ['--fix', '--reset-serve'] : fix ? ['--fix'] : [];
    const r = await this.cli(['setup', '--json', ...fixArgs, ...(skipAccount ? ['--skip-account'] : [])]);
    return r.stdout
      .split(/\r?\n/)
      .filter((l) => l.startsWith('{'))
      .map((l) => {
        try {
          return JSON.parse(l) as SetupStep;
        } catch {
          return undefined;
        }
      })
      .filter((s): s is SetupStep => !!s);
  }

  /**
   * Makes sure the bundled agent is installed and running. Returns 'running' if nothing had to be
   * done, 'installed' after a fresh install or upgrade, 'outdated' when a running agent is older
   * and `upgrade` is false (the caller asks first: restarting ends running Claude turns).
   */
  async ensure(opts: { upgrade?: boolean } = {}): Promise<'running' | 'installed' | 'outdated' | 'dev'> {
    if (!this.bundled) return 'dev';
    const version = this.bundledVersion!;
    const h = await health();
    if (h.ok && h.version && !olderThan(h.version, version)) return 'running';
    if (h.ok && !opts.upgrade) return 'outdated';

    const { dir } = this.paths(version);
    if (!existsSync(join(dir, 'agent', 'dist', 'cli.js'))) {
      await mkdir(join(RIFT_DIR, 'runtime'), { recursive: true, mode: 0o700 });
      const tmp = `${dir}.partial`;
      await rm(tmp, { recursive: true, force: true });
      await cp(this.bundle, tmp, { recursive: true });
      await rm(dir, { recursive: true, force: true });
      await cp(tmp, dir, { recursive: true });
      await rm(tmp, { recursive: true, force: true });
    }
    await this.register(version);
    await this.waitHealthy(version, 30_000);
    await this.pruneOld(version);
    return 'installed';
  }

  private async waitHealthy(version: string, ms: number): Promise<void> {
    const end = Date.now() + ms;
    while (Date.now() < end) {
      const h = await health();
      if (h.ok && h.version === version) return;
      await new Promise((r) => setTimeout(r, 750));
    }
    throw new Error('The Rift agent did not start. Run "Rift: Show Agent Log" for details.');
  }

  private async pruneOld(keep: string): Promise<void> {
    const { readdir } = await import('node:fs/promises');
    const root = join(RIFT_DIR, 'runtime');
    for (const v of await readdir(root).catch(() => [] as string[])) {
      if (v !== keep && !v.endsWith('.partial')) await rm(join(root, v), { recursive: true, force: true }).catch(() => undefined);
    }
  }

  get logFile(): string {
    return join(RIFT_DIR, 'logs', 'agent.log');
  }

  /** (Re)registers the login service for `version` and (re)starts it. */
  private async register(version: string): Promise<void> {
    const { node, cli } = this.paths(version);
    await mkdir(join(RIFT_DIR, 'logs'), { recursive: true, mode: 0o700 });
    if (process.platform === 'win32') return this.registerWindows(node, cli);
    if (process.platform === 'darwin') return this.registerMac(node, cli);
    return this.registerLinux(node, cli);
  }

  private async registerWindows(node: string, cli: string): Promise<void> {
    // A small Node launcher (not a .cmd: cmd.exe reads batch files in the OEM code page, so a
    // user folder with non-ASCII letters breaks every path in it, log included) starts the agent
    // with its output appended to the log. The registry value is UTF-16, so paths survive there.
    // `conhost --headless` keeps a console window from popping up at every login.
    const launcher = join(RIFT_DIR, 'runtime', 'start-agent.cjs');
    await writeFile(launcher, windowsLauncher(node, cli, this.logFile));
    await rm(join(RIFT_DIR, 'runtime', 'start-agent.cmd'), { force: true });
    await this.stopRunning();
    // Start at login through the per-user Run key. A logon Scheduled Task needs administrator
    // rights ("Access is denied" for standard users); HKCU never does.
    const r = await exec('reg', ['add', RUN_KEY, '/v', RUN_VALUE, '/t', 'REG_SZ', '/d', `conhost.exe --headless "${node}" "${launcher}"`, '/f']);
    if (r.code !== 0) throw new Error(`Could not register the Rift agent to start at login: ${(r.stderr || r.stdout).trim()}`);
    // Earlier builds used a Scheduled Task; drop it so the agent isn't started twice.
    await exec('schtasks', ['/Delete', '/F', '/TN', TASK]);
    await this.startWindows(node, cli);
  }

  /** Starts the agent now, detached, with its output in the log (no console window). */
  private async startWindows(node?: string, cli?: string): Promise<void> {
    if (!node || !cli) ({ node, cli } = this.paths());
    if (!existsSync(cli)) return;
    const { openSync, closeSync } = await import('node:fs');
    const fd = openSync(this.logFile, 'a');
    try {
      const child = spawn(node, [cli, 'serve'], { detached: true, stdio: ['ignore', fd, fd], windowsHide: true });
      child.on('error', (e) => void appendFile(this.logFile, `[launch] could not start ${node}: ${e.message}\r\n`).catch(() => undefined));
      child.on('exit', (code, sig) => void appendFile(this.logFile, `[launch] agent exited early (code ${code ?? sig})\r\n`).catch(() => undefined));
      child.unref();
      // Only report exits during startup; after that the extension host may go away first.
      setTimeout(() => child.removeAllListeners('exit'), 30_000).unref();
    } finally {
      closeSync(fd);
    }
  }

  /** Asks a running agent (any runtime) to shut down cleanly, then waits for it to go. */
  private async stopRunning(): Promise<void> {
    if (!(await health()).ok) return;
    await adminRequest('/shutdown').catch(() => undefined);
    for (let i = 0; i < 40 && (await health()).ok; i++) await new Promise((res) => setTimeout(res, 250));
  }

  private async registerMac(node: string, cli: string): Promise<void> {
    const plist = join(homedir(), 'Library', 'LaunchAgents', `${LABEL}.plist`);
    const xml = (s: string) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
    await mkdir(join(homedir(), 'Library', 'LaunchAgents'), { recursive: true });
    await writeFile(
      plist,
      `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>${LABEL}</string>
  <key>ProgramArguments</key><array><string>${xml(node)}</string><string>${xml(cli)}</string><string>serve</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>StandardOutPath</key><string>${xml(this.logFile)}</string>
  <key>StandardErrorPath</key><string>${xml(this.logFile)}</string>
</dict></plist>
`,
    );
    const uid = String(process.getuid?.() ?? '');
    const target = `gui/${uid}/${LABEL}`;
    await exec('launchctl', ['bootout', target]);
    // `bootout` returns before the old agent is gone; bootstrapping meanwhile fails with
    // "Bootstrap failed: 5: Input/output error". Wait for the job to unload, then retry a few times.
    for (let i = 0; i < 40 && (await exec('launchctl', ['print', target])).code === 0; i++) await sleep(250);
    let r = await exec('launchctl', ['bootstrap', `gui/${uid}`, plist]);
    for (let i = 0; i < 5 && r.code !== 0; i++) {
      await sleep(1000);
      if ((await exec('launchctl', ['print', target])).code === 0) {
        // Loaded after all (a late bootstrap went through): make sure it runs the new runtime.
        r = await exec('launchctl', ['kickstart', '-k', target]);
      } else r = await exec('launchctl', ['bootstrap', `gui/${uid}`, plist]);
    }
    if (r.code !== 0) throw new Error(`Could not start the Rift agent: ${(r.stderr || r.stdout).trim()}`);
  }

  private async registerLinux(node: string, cli: string): Promise<void> {
    const dir = join(homedir(), '.config', 'systemd', 'user');
    await mkdir(dir, { recursive: true });
    const q = (s: string) => `"${s.replace(/(["\\])/g, '\\$1')}"`;
    await writeFile(
      join(dir, UNIT),
      `[Unit]\nDescription=Rift agent\n\n[Service]\nExecStart=${q(node)} ${q(cli)} serve\nRestart=on-failure\nStandardOutput=append:${this.logFile}\nStandardError=append:${this.logFile}\n\n[Install]\nWantedBy=default.target\n`,
    );
    await exec('systemctl', ['--user', 'daemon-reload']);
    const r = await exec('systemctl', ['--user', 'enable', '--now', UNIT]);
    if (r.code !== 0) throw new Error(`Could not start the Rift agent: ${(r.stderr || r.stdout).trim()}`);
    await exec('systemctl', ['--user', 'restart', UNIT]);
  }

  /** Starts an installed but stopped agent. */
  async start(): Promise<void> {
    if (process.platform === 'win32') await this.startWindows();
    else if (process.platform === 'darwin') await exec('launchctl', ['kickstart', `gui/${process.getuid?.()}/${LABEL}`]);
    else await exec('systemctl', ['--user', 'start', UNIT]);
  }

  /** Removes the service and the installed runtimes (keeps ~/.rift config, pairings and history). */
  async uninstall(): Promise<void> {
    if (process.platform === 'win32') {
      await this.stopRunning();
      await exec('reg', ['delete', RUN_KEY, '/v', RUN_VALUE, '/f']);
      await exec('schtasks', ['/Delete', '/F', '/TN', TASK]);
    } else if (process.platform === 'darwin') {
      await exec('launchctl', ['bootout', `gui/${process.getuid?.()}/${LABEL}`]);
      await rm(join(homedir(), 'Library', 'LaunchAgents', `${LABEL}.plist`), { force: true });
    } else {
      await exec('systemctl', ['--user', 'disable', '--now', UNIT]);
      await rm(join(homedir(), '.config', 'systemd', 'user', UNIT), { force: true });
    }
    await rm(join(RIFT_DIR, 'runtime'), { recursive: true, force: true });
  }

  async readLog(lines = 200): Promise<string> {
    const txt = await readFile(this.logFile, 'utf8').catch(() => '');
    return txt.split(/\r?\n/).slice(-lines).join('\n');
  }
}

/** CommonJS launcher for the Windows Run key: starts the agent with output appended to the log. */
function windowsLauncher(node: string, cli: string, log: string): string {
  const j = JSON.stringify;
  return `const { spawn } = require('node:child_process');
const { openSync, appendFileSync } = require('node:fs');
const fd = openSync(${j(log)}, 'a');
const child = spawn(${j(node)}, [${j(cli)}, 'serve'], { detached: true, stdio: ['ignore', fd, fd], windowsHide: true });
child.on('error', (e) => appendFileSync(fd, '[launch] could not start the agent: ' + e.message + '\\r\\n'));
child.unref();
`;
}
