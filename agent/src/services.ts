import { execFile, type ChildProcess } from 'node:child_process';
import { existsSync, readdirSync, readFileSync, statSync } from 'node:fs';
import { isAbsolute, join } from 'node:path';
import type { EventBus } from './events.js';
import { detectFramework } from './frameworks.js';
import { safeRel } from './git.js';
import { readNodeLaunchConfigs } from './launchConfigs.js';
import { IS_WIN, spawnTool, toolEnv } from './proc.js';
import { RpcError } from './rpcError.js';

/** A long-running dev process (frontend dev server, backend API, worker…). */
export interface ServiceDef {
  name: string;
  /** Working directory relative to the project ('' = project root). */
  cwd: string;
  /** Program and arguments. Never a shell string. */
  command: string[];
  env: Record<string, string>;
  /** Known URL (from .rift/services.json); otherwise detected from the output. */
  url?: string;
  source: 'rift' | 'package' | 'launch' | 'framework';
  /** Preview priority (2 pages, 1 unknown, 0 API/assets); otherwise guessed from the name. */
  rank?: number;
}

export type ServiceState = 'starting' | 'running' | 'stopped' | 'crashed';

export interface ServiceInfo extends ServiceDef {
  state: ServiceState;
  /** Detected (or configured) local URL, e.g. http://localhost:5173/ */
  url?: string;
  pid?: number;
  startedAt?: number;
  exitCode?: number | null;
}

const SCRIPTS = ['dev', 'start', 'serve'];
/** Common app folders in a repo that holds a frontend and a backend side by side. */
const SUBDIRS = ['frontend', 'backend', 'web', 'client', 'server', 'api', 'app', 'site'];
const GROUP_DIRS = ['apps', 'packages', 'services'];
const LOG_LINES = 2000;
const KILL_GRACE_MS = 5000;

const ANSI = /\x1b\[[0-9;?]*[ -/]*[@-~]|\x1b\][^\x07]*\x07/g;
const LOCAL_URL = /\bhttps?:\/\/(?:localhost|127\.0\.0\.1|0\.0\.0\.0|\[::1?\]):\d{2,5}(?:\/[^\s'"`)\]]*)?/i;

// Servers that print a port but no URL (Spring's Tomcat, Go's `Listening on :8080`…).
const PORT_ONLY = /\b(?:listening|started|running|serving|available)\b.*?(?:\bport(?:\(s\))?\s*[:=]?\s*|\bon\s+:)(\d{2,5})\b/i;

export const stripAnsi = (s: string) => s.replace(ANSI, '');

/** The first local dev-server URL in a log line, with 0.0.0.0 / [::] turned into localhost. */
export function detectUrl(line: string): string | undefined {
  const clean = stripAnsi(line);
  const m = LOCAL_URL.exec(clean);
  if (!m) {
    const port = /https?:\/\//.test(clean) ? undefined : PORT_ONLY.exec(clean)?.[1];
    return port ? `http://localhost:${port}` : undefined;
  }
  return m[0].replace(/\/\/(?:0\.0\.0\.0|\[::1?\])/, '//localhost').replace(/[.,;:]+$/, '');
}

function readJson(file: string): any {
  try {
    return JSON.parse(readFileSync(file, 'utf8'));
  } catch {
    return undefined;
  }
}

const isDir = (p: string) => {
  try {
    return statSync(p).isDirectory();
  } catch {
    return false;
  }
};

/** npm / pnpm / yarn / bun, from the `packageManager` field or a lockfile in the folder or the project root. */
export function packageManager(dir: string, root: string): string {
  for (const d of dir === root ? [dir] : [dir, root]) {
    const field = readJson(join(d, 'package.json'))?.packageManager;
    if (typeof field === 'string') {
      const pm = field.split('@')[0];
      if (['npm', 'pnpm', 'yarn', 'bun'].includes(pm)) return pm;
    }
    if (existsSync(join(d, 'pnpm-lock.yaml'))) return 'pnpm';
    if (existsSync(join(d, 'yarn.lock'))) return 'yarn';
    if (existsSync(join(d, 'bun.lockb')) || existsSync(join(d, 'bun.lock'))) return 'bun';
    if (existsSync(join(d, 'package-lock.json'))) return 'npm';
  }
  return 'npm';
}

function packageService(project: string, rel: string, fallbackName: string): ServiceDef | undefined {
  const dir = join(project, rel);
  const scripts = readJson(join(dir, 'package.json'))?.scripts;
  if (!scripts || typeof scripts !== 'object') return undefined;
  const script = SCRIPTS.find((s) => typeof scripts[s] === 'string');
  if (!script) return undefined;
  return { name: rel ? fallbackName : script, cwd: rel, command: [packageManager(dir, project), 'run', script], env: {}, source: 'package' };
}

/**
 * A folder's services: its web framework (Laravel, Django, Rails…) and/or its package.json script.
 * Next to a framework that owns them, the script only builds assets (Laravel's Vite), so it is
 * named `assets` and ranked below the server the preview should open.
 */
function folderServices(project: string, rel: string, fallbackName: string): ServiceDef[] {
  const out: ServiceDef[] = [];
  const fw = detectFramework(join(project, rel), !rel);
  if (fw) {
    const rank = fw.pages ? (rel ? Math.max(1, serviceRank(fallbackName)) : 2) : undefined;
    out.push({ name: rel ? fallbackName : fw.id, cwd: rel, command: fw.command, env: fw.env ?? {}, source: 'framework', rank });
  }
  const pkg = packageService(project, rel, fallbackName);
  if (pkg && fw?.ownsAssets) out.push({ ...pkg, name: rel ? `${fallbackName}-assets` : 'assets', rank: 0 });
  else if (pkg && fw) out.push({ ...pkg, name: rel ? `${fallbackName}-${pkg.command.at(-1)}` : pkg.name });
  else if (pkg) out.push(pkg);
  return out;
}

/** `.rift/services.json`: `{ "services": [{ name, command: [..], cwd?, env?, url? }] }`. */
function riftServices(project: string, errors: string[]): ServiceDef[] | undefined {
  const file = join(project, '.rift', 'services.json');
  if (!existsSync(file)) return undefined;
  const json = readJson(file);
  if (!json || !Array.isArray(json.services)) {
    errors.push('.rift/services.json: expected { "services": [...] }');
    return [];
  }
  const out: ServiceDef[] = [];
  for (const [i, s] of json.services.entries()) {
    const label = typeof s?.name === 'string' && s.name ? s.name : `#${i + 1}`;
    if (typeof s?.name !== 'string' || !s.name.trim()) {
      errors.push(`.rift/services.json: service ${label} needs a name`);
      continue;
    }
    if (!Array.isArray(s.command) || !s.command.length || !s.command.every((a: unknown) => typeof a === 'string' && a.length)) {
      errors.push(`.rift/services.json: "${label}" needs "command" as an array of strings, e.g. ["npm", "run", "dev"]`);
      continue;
    }
    let cwd = '';
    if (typeof s.cwd === 'string' && s.cwd && s.cwd !== '.') {
      try {
        cwd = safeRel(project, s.cwd);
      } catch {
        errors.push(`.rift/services.json: "${label}" has a cwd outside the project`);
        continue;
      }
    }
    const env: Record<string, string> = {};
    for (const [k, v] of Object.entries(s.env ?? {})) if (typeof v === 'string' || typeof v === 'number') env[k] = String(v);
    const url = typeof s.url === 'string' && detectUrl(s.url) ? s.url : undefined;
    out.push({ name: s.name.trim(), cwd, command: s.command, env, url, source: 'rift' });
  }
  return out;
}

/**
 * The project's services. `.rift/services.json` wins when present; otherwise web frameworks and
 * `dev`/`start`/`serve` scripts from package.json (root, or common app folders) plus Node launch
 * configurations.
 */
export function discoverServices(project: string): { services: ServiceDef[]; errors: string[] } {
  const errors: string[] = [];
  const explicit = riftServices(project, errors);
  if (explicit) return { services: dedupe(explicit), errors };

  const found: ServiceDef[] = folderServices(project, '', '');
  const hasRoot = found.length > 0;
  for (const d of SUBDIRS) if (isDir(join(project, d))) found.push(...folderServices(project, d, d));
  // Monorepo packages only when the root doesn't already start everything (turbo, nx, concurrently…).
  if (!hasRoot) {
    for (const g of GROUP_DIRS) {
      if (!isDir(join(project, g))) continue;
      for (const name of readdirSync(join(project, g)).sort()) {
        if (name.startsWith('.') || !isDir(join(project, g, name))) continue;
        found.push(...folderServices(project, `${g}/${name}`, name));
      }
    }
  }
  for (const c of readNodeLaunchConfigs(project)) found.push({ name: c.name, cwd: c.cwd, command: c.command, env: c.env, source: 'launch' });
  return { services: dedupe(found), errors };
}

function dedupe(list: ServiceDef[]): ServiceDef[] {
  const seen = new Set<string>();
  return list.filter((s) => !seen.has(s.name) && !!seen.add(s.name));
}

interface Running {
  info: ServiceInfo;
  proc: ChildProcess;
  logs: Array<{ line: string; error: boolean; ts: number }>;
  stopping: boolean;
}

/**
 * Runs a project's dev processes (several per project). Each runs in its own process group so
 * Stop also ends what npm/pnpm spawned. Logs and states are published as `service.log` /
 * `service.state` events; the first local URL a service prints becomes its preview URL.
 */
export class ServiceRunner {
  private procs = new Map<string, Running>(); // `${project}\0${name}`
  /** Called when a service reports its URL for the first time in a run. */
  onUrl?: (project: string, service: ServiceInfo) => void;

  constructor(private bus: EventBus) {}

  private key = (project: string, name: string) => `${project}\0${name}`;

  list(project: string): { services: ServiceInfo[]; errors: string[] } {
    const { services, errors } = discoverServices(project);
    const out: ServiceInfo[] = services.map((d) => {
      const r = this.procs.get(this.key(project, d.name));
      return r ? { ...r.info } : { ...d, state: 'stopped' };
    });
    // A running service whose definition has since disappeared still shows (so it can be stopped).
    for (const [key, r] of this.procs) {
      const live = r.info.state === 'starting' || r.info.state === 'running';
      if (live && key === this.key(project, r.info.name) && !out.some((s) => s.name === r.info.name)) out.push({ ...r.info });
    }
    return { services: out, errors };
  }

  get(project: string, name: string): ServiceInfo | undefined {
    const r = this.procs.get(this.key(project, name));
    return r ? { ...r.info } : undefined;
  }

  private live(project: string): ServiceInfo[] {
    return [...this.procs].filter(([key, r]) => key === this.key(project, r.info.name) && r.info.state === 'running' && r.info.url).map(([, r]) => r.info);
  }

  /** The URL to preview: the best-ranked running service (frontends before backends). */
  primaryUrl(project: string): string | undefined {
    return this.live(project).sort((a, b) => rankOf(b) - rankOf(a))[0]?.url;
  }

  /** The running service whose URL has the same origin as `url`, if any. */
  serviceAt(project: string, url: string): ServiceInfo | undefined {
    const origin = originOf(url);
    return origin ? this.live(project).find((s) => originOf(s.url!) === origin) : undefined;
  }

  private def(project: string, name: string): ServiceDef {
    const d = discoverServices(project).services.find((s) => s.name === name);
    if (!d) throw new RpcError('NO_SERVICE', `No service named "${name}"`);
    return d;
  }

  async start(project: string, name: string): Promise<ServiceInfo> {
    const existing = this.procs.get(this.key(project, name));
    if (existing && (existing.info.state === 'starting' || existing.info.state === 'running')) return { ...existing.info };
    const d = this.def(project, name);
    const cwd = join(project, d.cwd);
    if (!isDir(cwd)) throw new RpcError('BAD_PATH', `Folder ${d.cwd} does not exist`);
    const env = { ...toolEnv(), FORCE_COLOR: '0', NO_COLOR: '1', BROWSER: 'none', ...d.env };
    // `bin/dev`, `.venv/bin/python`, `./mvnw` are relative to the service folder.
    const c0 = d.command[0];
    const program = (c0.includes('/') || (IS_WIN && c0.includes('\\'))) && !isAbsolute(c0) ? join(cwd, c0) : c0;
    const proc = spawnTool(program, d.command.slice(1), { cwd, env, detached: true, stdio: ['ignore', 'pipe', 'pipe'] });
    const info: ServiceInfo = { ...d, state: d.url ? 'running' : 'starting', pid: proc.pid, startedAt: Date.now() };
    const run: Running = { info, proc, logs: existing?.logs ?? [], stopping: false };
    this.procs.set(this.key(project, name), run);
    this.log(project, run, `$ ${d.command.join(' ')}${d.cwd ? `  (in ${d.cwd})` : ''}`, false);
    this.emitState(project, info);

    for (const [stream, error] of [[proc.stdout!, false], [proc.stderr!, true]] as const) {
      let buf = '';
      stream.setEncoding('utf8');
      stream.on('data', (chunk: string) => {
        buf += chunk;
        let nl: number;
        while ((nl = buf.search(/\r?\n|\r/)) >= 0) {
          const line = buf.slice(0, nl);
          buf = buf.slice(nl + (buf[nl] === '\r' && buf[nl + 1] === '\n' ? 2 : 1));
          this.onLine(project, run, line, error);
        }
        if (buf.length > 64 * 1024) {
          this.onLine(project, run, buf, error);
          buf = '';
        }
      });
    }
    proc.on('error', (e) => {
      this.log(project, run, `Could not start ${d.command[0]}: ${e.message}`, true);
      info.state = 'crashed';
      this.emitState(project, info);
    });
    proc.on('exit', (code, signal) => {
      if (this.procs.get(this.key(project, name)) !== run) return;
      info.exitCode = code;
      info.pid = undefined;
      info.state = run.stopping || code === 0 ? 'stopped' : 'crashed';
      this.log(project, run, run.stopping ? 'Stopped.' : `Exited with ${code ?? signal}.`, info.state === 'crashed');
      this.emitState(project, info);
    });
    return { ...info };
  }

  private onLine(project: string, run: Running, raw: string, error: boolean): void {
    const line = stripAnsi(raw).trimEnd();
    if (!line.trim()) return;
    this.log(project, run, line, error);
    if (run.info.url || run.stopping) return;
    const url = detectUrl(line);
    if (!url) return;
    run.info.url = url;
    run.info.state = 'running';
    this.emitState(project, run.info);
    this.onUrl?.(project, { ...run.info });
  }

  async stop(project: string, name: string): Promise<void> {
    const run = this.procs.get(this.key(project, name));
    if (!run || run.info.state === 'stopped' || run.info.state === 'crashed') return;
    run.stopping = true;
    const pid = run.proc.pid;
    if (!pid || run.proc.exitCode !== null) return;
    const exited = new Promise<void>((r) => run.proc.once('exit', () => r()));
    killGroup(pid, 'SIGTERM');
    const timer = setTimeout(() => killGroup(pid, 'SIGKILL'), KILL_GRACE_MS);
    await exited;
    clearTimeout(timer);
    // Children that ignored SIGTERM but outlived the leader.
    killGroup(pid, 'SIGKILL');
  }

  async restart(project: string, name: string): Promise<ServiceInfo> {
    await this.stop(project, name);
    const run = this.procs.get(this.key(project, name));
    if (run) run.info.url = undefined;
    return this.start(project, name);
  }

  logs(project: string, name: string, limit = 500): Array<{ line: string; error: boolean; ts: number }> {
    const run = this.procs.get(this.key(project, name));
    return run ? run.logs.slice(-Math.max(1, Math.min(limit, LOG_LINES))) : [];
  }

  stopAll(): void {
    for (const r of this.procs.values()) {
      if (r.proc.pid && r.proc.exitCode === null) {
        r.stopping = true;
        killGroup(r.proc.pid, 'SIGTERM');
      }
    }
  }

  private emitState(project: string, info: ServiceInfo): void {
    this.bus.publish('service.state', { ...info }, { project });
  }

  private log(project: string, run: Running, text: string, error: boolean): void {
    const line = text.slice(0, 2000);
    const ts = Date.now();
    run.logs.push({ line, error, ts });
    if (run.logs.length > LOG_LINES) run.logs.splice(0, run.logs.length - LOG_LINES);
    this.bus.publish('service.log', { name: run.info.name, line, error }, { project });
  }
}

/** Preview priority of a service: its own `rank`, else guessed from its name. */
export const rankOf = (s: { name: string; rank?: number }) => s.rank ?? serviceRank(s.name);

/** 2 = looks like a frontend, 0 = looks like a backend, 1 = can't tell (e.g. a root `dev` script). */
export function serviceRank(name: string): number {
  if (/front|web|client|ui\b|app|site|next|vite/i.test(name)) return 2;
  if (/api|back|server|worker|db|queue/i.test(name)) return 0;
  return 1;
}

function originOf(url: string): string | undefined {
  try {
    return new URL(url.replace('//127.0.0.1', '//localhost')).origin;
  } catch {
    return undefined;
  }
}

function killGroup(pid: number, signal: NodeJS.Signals): void {
  if (IS_WIN) {
    // No process groups on Windows: taskkill /T walks the tree (npm → node → vite …).
    execFile('taskkill', ['/pid', String(pid), '/T', '/F'], { windowsHide: true }, () => undefined);
    return;
  }
  try {
    process.kill(-pid, signal);
  } catch {
    try {
      process.kill(pid, signal);
    } catch {
      /* already gone */
    }
  }
}
