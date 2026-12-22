import { execFile, spawn, type ChildProcess } from 'node:child_process';
import { appendFile, cp, mkdir, readFile, rename, rm, writeFile } from 'node:fs/promises';
import { existsSync, readFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { createInterface } from 'node:readline';
import { adminRequest, health, RIFT_DIR } from '../../../shared/agentLocal';
import type { SetupStep } from '../common/api';

export { health };

/**
 * Installs the agent that ships inside the desktop app's resources:
 *   <resources>/runtime/node/…   Node.js for this platform
 *   <resources>/runtime/agent/…  agent dist + production node_modules + vendor/
 * It is copied to ~/.rift/runtime/<version> (so updating or removing the app doesn't pull it from
 * under a running agent) and registered as a per-user background service that starts at login:
 * the HKCU Run key on Windows, a LaunchAgent on macOS, a systemd user unit on Linux.
 * On macOS, Node is "Rift Agent.app" and lives at one fixed path (~/.rift/Rift Agent.app) shared by
 * all versions: privacy permissions stick to it instead of piling up as "node" on every update.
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
const MAC_APP = 'Rift Agent.app';

function exec(file: string, args: string[], timeout = 30_000): Promise<{ code: number; stdout: string; stderr: string }> {
  return new Promise((resolve) => {
    execFile(file, args, { timeout, windowsHide: true, maxBuffer: 8 * 1024 * 1024 }, (err, stdout, stderr) => {
      resolve({ code: err ? Number((err as any).code ?? 1) || 1 : 0, stdout: String(stdout), stderr: String(stderr) });
    });
  });
}

/**
 * Recursive delete that rides out Windows' transient EBUSY/EPERM/ENOTEMPTY (Defender and the
 * search indexer briefly hold freshly written files); Node retries those only with maxRetries.
 */
function rmDir(path: string): Promise<void> {
  return rm(path, { recursive: true, force: true, maxRetries: 10, retryDelay: 200 });
}

async function renameRetry(from: string, to: string): Promise<void> {
  for (let i = 0; ; i++) {
    try {
      return await rename(from, to);
    } catch (e: any) {
      if (i >= 10 || !['EBUSY', 'EPERM', 'EACCES', 'ENOTEMPTY'].includes(e?.code)) throw e;
      await sleep(200 * (i + 1));
    }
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
  /** `bundle` is the staged runtime folder (`<resources>/runtime`). */
  constructor(private bundle: string) {}

  /** False in a development build (the agent then runs from the checkout: RIFT_AGENT_DIR or scripts/setup.sh). */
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
    const node = process.platform === 'darwin' ? macNode(RIFT_DIR) : bundledNode(dir);
    return { node, cli: join(dir, 'agent', 'dist', 'cli.js'), dir };
  }

  /** Node + cli.js to run the CLI with: the installed runtime, else the bundled copy, else a checkout (`RIFT_AGENT_DIR`). */
  private cliCommand(): { node: string; cli: string } | undefined {
    const dev = process.env.RIFT_AGENT_DIR;
    if (dev) return { node: process.env.RIFT_NODE ?? 'node', cli: join(dev, 'dist', 'cli.js') };
    if (!this.bundled) return undefined;
    const installed = this.paths();
    if (existsSync(installed.cli) && existsSync(installed.node)) return installed;
    // Before the first install, run the copy inside the app.
    return { node: bundledNode(this.bundle), cli: join(this.bundle, 'agent', 'dist', 'cli.js') };
  }

  get canRunCli(): boolean {
    return !!this.cliCommand();
  }

  /** Runs the CLI (`setup --json`, `config`, …) to completion. */
  cli(args: string[], timeout = 90_000): Promise<{ code: number; stdout: string; stderr: string }> {
    const c = this.cliCommand();
    if (!c) return Promise.resolve({ code: 1, stdout: '', stderr: 'No Rift agent in this build' });
    return exec(c.node, [...NODE_FLAGS, c.cli, ...args], timeout);
  }

  /**
   * `rift setup --json`, reporting each step as soon as the CLI prints it (the checks take a few
   * seconds each: Tailscale, HTTPS, ffmpeg, simulators).
   */
  setup(fix: boolean | 'reset-serve', onStep: (s: SetupStep) => void, skipAccount = false): Promise<SetupStep[]> {
    const c = this.cliCommand();
    if (!c) return Promise.resolve([]);
    const fixArgs = fix === 'reset-serve' ? ['--fix', '--reset-serve'] : fix ? ['--fix'] : [];
    const args = [...NODE_FLAGS, c.cli, 'setup', '--json', ...fixArgs, ...(skipAccount ? ['--skip-account'] : [])];
    return new Promise((resolve) => {
      const steps: SetupStep[] = [];
      let child: ChildProcess;
      try {
        child = spawn(c.node, args, { windowsHide: true, stdio: ['ignore', 'pipe', 'pipe'] });
      } catch {
        return resolve(steps);
      }
      const timer = setTimeout(() => child.kill(), 180_000);
      createInterface({ input: child.stdout! }).on('line', (l) => {
        if (!l.startsWith('{')) return;
        try {
          const s = JSON.parse(l) as SetupStep;
          steps.push(s);
          onStep(s);
        } catch {
          /* not a step */
        }
      });
      child.stderr!.resume();
      child.on('error', () => undefined);
      child.on('close', () => {
        clearTimeout(timer);
        resolve(steps);
      });
    });
  }

  /**
   * Makes sure the bundled agent is installed and running. Returns 'running' if nothing had to be
   * done, 'installed' after a fresh install or upgrade, 'outdated' when a running agent is older
   * and `upgrade` is false (the caller asks first: restarting ends running Claude turns).
   */
  ensure(opts: { upgrade?: boolean } = {}): Promise<'running' | 'installed' | 'outdated' | 'dev'> {
    // One install at a time: the launch-time install and a "Start agent" click used to run
    // concurrently, both copying into and deleting the same folder (ENOTEMPTY on Windows).
    const key = opts.upgrade ? 'upgrade' : 'plain';
    const prev = this.ensuring;
    if (prev && (prev.key === key || prev.key === 'upgrade')) return prev.p;
    const p = (async () => {
      if (prev) await prev.p.catch(() => undefined);
      return this.doEnsure(opts);
    })().finally(() => {
      if (this.ensuring?.p === p) this.ensuring = undefined;
    });
    this.ensuring = { key, p };
    return p;
  }

  private ensuring?: { key: 'upgrade' | 'plain'; p: Promise<'running' | 'installed' | 'outdated' | 'dev'> };

  private async doEnsure(opts: { upgrade?: boolean }): Promise<'running' | 'installed' | 'outdated' | 'dev'> {
    if (!this.bundled) return 'dev';
    const version = this.bundledVersion!;
    const h = await health();
    if (h.ok && h.version && !olderThan(h.version, version)) return 'running';
    if (h.ok && !opts.upgrade) return 'outdated';

    const { dir } = this.paths(version);
    if (!existsSync(join(dir, 'agent', 'dist', 'cli.js'))) {
      await mkdir(join(RIFT_DIR, 'runtime'), { recursive: true, mode: 0o700 });
      // Copy to a fresh temp folder, then rename into place. A leftover from an earlier attempt is
      // removed best-effort: on Windows, antivirus/indexer handles can keep it busy for a while.
      await rmDir(`${dir}.partial`).catch(() => undefined);
      const tmp = `${dir}.partial-${Date.now()}`;
      const macApp = join(this.bundle, 'node', MAC_APP); // installed separately below
      await cp(this.bundle, tmp, { recursive: true, filter: (src) => src !== macApp });
      await rmDir(dir);
      await renameRetry(tmp, dir);
    }
    if (process.platform === 'darwin') await this.installMacApp();
    await this.register(version);
    await this.waitHealthy(version, 30_000);
    await this.pruneOld(version);
    return 'installed';
  }

  /**
   * Puts "Rift Agent.app" at its fixed path. Left alone when it is already the same. Otherwise
   * swapped by rename, never written over: a running agent keeps its own (old) file.
   */
  private async installMacApp(): Promise<void> {
    const from = join(this.bundle, 'node', MAC_APP);
    const to = join(RIFT_DIR, MAC_APP);
    if (await sameMacApp(from, to)) return;
    const tmp = `${to}.partial`;
    await rmDir(tmp);
    await cp(from, tmp, { recursive: true });
    await rmDir(to);
    await renameRetry(tmp, to);
  }

  private async waitHealthy(version: string | undefined, ms: number): Promise<void> {
    const end = Date.now() + ms;
    while (Date.now() < end) {
      const h = await health();
      if (h.ok && (!version || h.version === version)) return;
      await new Promise((r) => setTimeout(r, 750));
    }
    throw new Error('The Rift agent did not start. Open Logs for details.');
  }

  private async pruneOld(keep: string): Promise<void> {
    const { readdir } = await import('node:fs/promises');
    const root = join(RIFT_DIR, 'runtime');
    for (const v of await readdir(root).catch(() => [] as string[])) {
      if (v !== keep) await rmDir(join(root, v)).catch(() => undefined);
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
      const child = spawn(node, [...NODE_FLAGS, cli, 'serve'], { detached: true, stdio: ['ignore', fd, fd], windowsHide: true });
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
  <key>ProgramArguments</key><array><string>${xml(node)}</string>${NODE_FLAGS.map((f) => `<string>${f}</string>`).join('')}<string>${xml(cli)}</string><string>serve</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>StandardOutPath</key><string>${xml(this.logFile)}</string>
  <key>StandardErrorPath</key><string>${xml(this.logFile)}</string>
</dict></plist>
`,
    );
    await exec('launchctl', ['bootout', macTarget()]);
    await bootstrapMac(plist);
  }

  private async registerLinux(node: string, cli: string): Promise<void> {
    const dir = join(homedir(), '.config', 'systemd', 'user');
    await mkdir(dir, { recursive: true });
    const q = (s: string) => `"${s.replace(/(["\\])/g, '\\$1')}"`;
    await writeFile(
      join(dir, UNIT),
      `[Unit]\nDescription=Rift agent\n\n[Service]\nExecStart=${q(node)} ${NODE_FLAGS.join(' ')} ${q(cli)} serve\nRestart=on-failure\nStandardOutput=append:${this.logFile}\nStandardError=append:${this.logFile}\n\n[Install]\nWantedBy=default.target\n`,
    );
    await exec('systemctl', ['--user', 'daemon-reload']);
    const r = await exec('systemctl', ['--user', 'enable', '--now', UNIT]);
    if (r.code !== 0) throw new Error(`Could not start the Rift agent: ${(r.stderr || r.stdout).trim()}`);
    await exec('systemctl', ['--user', 'restart', UNIT]);
  }

  /** True if the login service is registered (the agent starts at login). */
  get registered(): boolean {
    if (process.platform === 'darwin') return existsSync(this.plistPath);
    if (process.platform === 'linux') return existsSync(join(homedir(), '.config', 'systemd', 'user', UNIT));
    return existsSync(join(RIFT_DIR, 'runtime', 'start-agent.cjs'));
  }

  private get plistPath(): string {
    return join(homedir(), 'Library', 'LaunchAgents', `${LABEL}.plist`);
  }

  /** Starts an installed but stopped agent (a development build: the checkout's) and waits until it answers. */
  async start(): Promise<void> {
    if ((await health()).ok) return;
    if (!this.bundled) await this.startDev();
    else if (process.platform === 'win32') await this.startWindows();
    else if (process.platform === 'darwin') {
      // Stopped with `bootout`: load it again. Still loaded (crashed, throttled): kick it.
      if ((await exec('launchctl', ['print', macTarget()])).code === 0) await exec('launchctl', ['kickstart', macTarget()]);
      else await bootstrapMac(this.plistPath);
    } else await exec('systemctl', ['--user', 'start', UNIT]);
    await this.waitHealthy(undefined, 30_000);
  }

  /**
   * Development build: runs the checkout's agent the way `npm run dev` does (tsx on src/, so no
   * build step), detached and logging to the usual file, so it outlives the app like the service.
   */
  private async startDev(): Promise<void> {
    const dir = process.env.RIFT_AGENT_DIR;
    if (!dir) throw new Error('No agent checkout found (set RIFT_AGENT_DIR).');
    const tsx = join(dir, 'node_modules', 'tsx', 'dist', 'cli.mjs');
    const built = join(dir, 'dist', 'cli.js');
    if (!existsSync(tsx) && !existsSync(built)) throw new Error('The agent checkout is not set up yet: run npm install in agent/.');
    const args = [...NODE_FLAGS, ...(existsSync(tsx) ? [tsx, join('src', 'cli.ts'), 'serve'] : [built, 'serve'])];
    await mkdir(join(RIFT_DIR, 'logs'), { recursive: true, mode: 0o700 });
    const { openSync, closeSync } = await import('node:fs');
    const fd = openSync(this.logFile, 'a');
    try {
      const node = process.env.RIFT_NODE ?? 'node';
      const child = spawn(node, args, { cwd: dir, detached: true, stdio: ['ignore', fd, fd], windowsHide: true });
      child.on('error', (e) => void appendFile(this.logFile, `[launch] could not start ${node}: ${e.message}\n`).catch(() => undefined));
      child.unref();
    } finally {
      closeSync(fd);
    }
  }

  /**
   * Stops the agent until it is started again (or the next login). On macOS the LaunchAgent has
   * KeepAlive, so it is unloaded rather than just asked to quit.
   */
  async stop(): Promise<void> {
    if (process.platform === 'darwin') {
      await exec('launchctl', ['bootout', `gui/${process.getuid?.()}/${LABEL}`]);
      await this.stopRunning(); // an agent started by hand (`rift serve`)
    } else if (process.platform === 'linux') {
      await exec('systemctl', ['--user', 'stop', UNIT]);
      await this.stopRunning();
    } else {
      await this.stopRunning();
    }
    for (let i = 0; i < 40 && (await health()).ok; i++) await sleep(250);
    if ((await health()).ok) throw new Error('The Rift agent did not stop.');
  }

  async restart(): Promise<void> {
    await this.stop();
    await this.start();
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
    await rmDir(join(RIFT_DIR, 'runtime'));
    await rmDir(join(RIFT_DIR, MAC_APP));
  }

  async readLog(lines = 200): Promise<string> {
    const txt = await readFile(this.logFile, 'utf8').catch(() => '');
    return txt.split(/\r?\n/).slice(-lines).join('\n');
  }
}

/** The agent's Node executable inside "Rift Agent.app" in `dir`. */
function macNode(dir: string): string {
  return join(dir, MAC_APP, 'Contents', 'MacOS', 'rift-agent');
}

/** Node inside a staged runtime folder. */
function bundledNode(runtime: string): string {
  if (process.platform === 'win32') return join(runtime, 'node', 'node.exe');
  if (process.platform === 'darwin') return macNode(join(runtime, 'node'));
  return join(runtime, 'node', 'bin', 'node');
}

/** Same executable (signature included), Info.plist and sealed resources. */
async function sameMacApp(a: string, b: string): Promise<boolean> {
  for (const f of ['Info.plist', '_CodeSignature/CodeResources', 'MacOS/rift-agent']) {
    const [x, y] = await Promise.all([a, b].map((d) => readFile(join(d, 'Contents', f)).catch(() => undefined)));
    if (!x || !y || !x.equals(y)) return false;
  }
  return true;
}

function macTarget(): string {
  return `gui/${process.getuid?.() ?? ''}/${LABEL}`;
}

/**
 * Loads the LaunchAgent. `bootout` returns before the old agent is gone, and bootstrapping
 * meanwhile fails with "Bootstrap failed: 5: Input/output error" (a Restart right after a Stop
 * hits this every time). Waits for the job to unload, then retries a few times.
 */
async function bootstrapMac(plist: string): Promise<void> {
  const target = macTarget();
  const domain = `gui/${process.getuid?.() ?? ''}`;
  for (let i = 0; i < 40 && (await exec('launchctl', ['print', target])).code === 0; i++) await sleep(250);
  let r = await exec('launchctl', ['bootstrap', domain, plist]);
  for (let i = 0; i < 5 && r.code !== 0; i++) {
    await sleep(1000);
    if ((await exec('launchctl', ['print', target])).code === 0) {
      // Loaded after all (a late bootstrap went through): make sure it runs the current plist.
      r = await exec('launchctl', ['kickstart', '-k', target]);
    } else r = await exec('launchctl', ['bootstrap', domain, plist]);
  }
  if (r.code !== 0) throw new Error(`Could not start the Rift agent: ${(r.stderr || r.stdout).trim()}`);
}

/**
 * Node flags for every agent process. `node:sqlite` prints an ExperimentalWarning on stderr at
 * each start; error messages built from stderr would show it instead of the real failure.
 */
const NODE_FLAGS = ['--disable-warning=ExperimentalWarning'];

/** CommonJS launcher for the Windows Run key: starts the agent with output appended to the log. */
function windowsLauncher(node: string, cli: string, log: string): string {
  const j = JSON.stringify;
  return `const { spawn } = require('node:child_process');
const { openSync, appendFileSync } = require('node:fs');
const fd = openSync(${j(log)}, 'a');
const child = spawn(${j(node)}, [...${j(NODE_FLAGS)}, ${j(cli)}, 'serve'], { detached: true, stdio: ['ignore', fd, fd], windowsHide: true });
child.on('error', (e) => appendFileSync(fd, '[launch] could not start the agent: ' + e.message + '\\r\\n'));
child.unref();
`;
}
