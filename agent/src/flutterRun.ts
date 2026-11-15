import { spawn, type ChildProcessWithoutNullStreams } from 'node:child_process';
import { existsSync } from 'node:fs';
import { join } from 'node:path';
import type { EventBus } from './events.js';
import { launchArgs, readLaunchConfigs, type LaunchConfig } from './launchConfigs.js';
import { TOOLS, toolEnv } from './proc.js';
import { RpcError } from './rpcError.js';

export type AppState = 'starting' | 'running' | 'reloading' | 'stopped' | 'failed';

export interface RunningApp {
  project: string;
  deviceId: string;
  appId?: string;
  state: AppState;
  /** Launch configuration name from .vscode/launch.json, if one was used. */
  config?: string;
  dtdUri?: string;
  vmServiceUri?: string;
  startedAt: number;
}

/**
 * Drives `flutter run --machine` (the daemon JSON-RPC protocol on stdin/stdout) so hot reload and
 * restart are buttons, not prompts. One running app per project.
 */
export class FlutterRunner {
  private apps = new Map<string, { info: RunningApp; proc: ChildProcessWithoutNullStreams; nextId: number; waiters: Map<number, (r: any) => void> }>();

  /** Last launch configuration picked per project, so the next Run (or Claude's run_app) reuses it. */
  private picked = new Map<string, string>();

  constructor(private bus: EventBus) {}

  /** The project's Dart launch configurations and the one Run will use. */
  configs(project: string): { configs: LaunchConfig[]; selected?: string } {
    const configs = readLaunchConfigs(project);
    const want = this.picked.get(project);
    return { configs, selected: configs.find((c) => c.name === want)?.name ?? configs[0]?.name };
  }

  get(project: string): RunningApp | undefined {
    return this.apps.get(project)?.info;
  }

  list(): RunningApp[] {
    return [...this.apps.values()].map((a) => a.info);
  }

  /**
   * `config` names a launch.json configuration; omitted = the last one picked (or the first).
   * Pass `config: ''` to run without one.
   */
  async run(project: string, deviceId: string, opts: { release?: boolean; config?: string } = {}): Promise<RunningApp> {
    const { configs, selected } = this.configs(project);
    const name = opts.config ?? selected;
    const cfg: LaunchConfig | undefined = name ? configs.find((c) => c.name === name) : undefined;
    if (name && !cfg) throw new RpcError('NO_CONFIG', `No launch configuration named "${name}"`);
    if (opts.config !== undefined) this.picked.set(project, opts.config);
    const cwd = cfg ? join(project, cfg.cwd) : project;
    if (!existsSync(join(cwd, 'pubspec.yaml'))) throw new RpcError('NOT_FLUTTER', 'This project has no pubspec.yaml');
    const existing = this.apps.get(project);
    if (existing && existing.info.state !== 'stopped' && existing.info.state !== 'failed') {
      if (existing.info.deviceId === deviceId && existing.info.config === cfg?.name) return existing.info;
      await this.stop(project);
    }
    const args = ['--print-dtd', 'run', '--machine', '-d', deviceId];
    if (cfg) args.push(...launchArgs(cfg));
    if (opts.release && !args.includes('--release')) args.push('--release');
    const proc = spawn(TOOLS.flutter, args, { cwd, env: { ...toolEnv(), ...cfg?.env } });
    const info: RunningApp = { project, deviceId, config: cfg?.name, state: 'starting', startedAt: Date.now() };
    const entry = { info, proc, nextId: 1, waiters: new Map<number, (r: any) => void>() };
    this.apps.set(project, entry);
    this.emitState(info);

    let buf = '';
    proc.stdout.setEncoding('utf8');
    proc.stdout.on('data', (chunk: string) => {
      buf += chunk;
      let nl: number;
      while ((nl = buf.indexOf('\n')) >= 0) {
        const line = buf.slice(0, nl).trim();
        buf = buf.slice(nl + 1);
        this.onLine(entry, line);
      }
    });
    proc.stderr.setEncoding('utf8');
    proc.stderr.on('data', (d: string) => this.log(project, d, true));
    proc.on('exit', (code) => {
      info.state = code === 0 || info.state === 'stopped' ? 'stopped' : 'failed';
      this.emitState(info);
      for (const w of entry.waiters.values()) w({ error: 'process exited' });
    });
    return info;
  }

  private onLine(entry: { info: RunningApp; waiters: Map<number, (r: any) => void> }, line: string): void {
    const info = entry.info;
    if (line.startsWith('[{') && line.endsWith('}]')) {
      let msgs: any[];
      try {
        msgs = JSON.parse(line);
      } catch {
        return this.log(info.project, line);
      }
      for (const m of msgs) {
        if (m.id !== undefined && entry.waiters.has(m.id)) {
          entry.waiters.get(m.id)!(m);
          entry.waiters.delete(m.id);
          continue;
        }
        const p = m.params ?? {};
        switch (m.event) {
          case 'app.start':
            info.appId = p.appId;
            break;
          case 'app.debugPort':
            info.vmServiceUri = p.wsUri;
            break;
          case 'app.started':
            info.state = 'running';
            this.emitState(info);
            break;
          case 'app.log':
            this.log(info.project, p.log, !!p.error);
            break;
          case 'app.progress':
            if (p.message) this.log(info.project, p.message);
            break;
          case 'daemon.logMessage':
            this.log(info.project, p.message, p.level === 'error');
            break;
          case 'app.stop':
            info.state = p.error ? 'failed' : 'stopped';
            if (p.error) this.log(info.project, p.error, true);
            this.emitState(info);
            break;
        }
      }
      return;
    }
    const dtd = /Dart Tooling Daemon.*?(wss?:\/\/\S+)/i.exec(line);
    if (dtd) {
      info.dtdUri = dtd[1];
      this.emitState(info);
    }
    if (line) this.log(info.project, line);
  }

  private request(project: string, method: string, params: Record<string, unknown>, timeoutMs = 120_000): Promise<any> {
    const entry = this.apps.get(project);
    if (!entry || !entry.info.appId) throw new RpcError('NOT_RUNNING', 'The app is not running');
    const id = entry.nextId++;
    entry.proc.stdin.write(JSON.stringify([{ id, method, params }]) + '\n');
    return new Promise((resolve, reject) => {
      const t = setTimeout(() => {
        entry.waiters.delete(id);
        reject(new RpcError('TIMEOUT', `${method} timed out`));
      }, timeoutMs);
      entry.waiters.set(id, (r) => {
        clearTimeout(t);
        if (r.error) reject(new RpcError('FLUTTER_ERROR', typeof r.error === 'string' ? r.error : JSON.stringify(r.error)));
        else resolve(r.result);
      });
    });
  }

  async reload(project: string, full = false): Promise<{ ok: boolean; message?: string }> {
    const entry = this.apps.get(project);
    if (!entry || entry.info.state !== 'running') throw new RpcError('NOT_RUNNING', 'The app is not running');
    entry.info.state = 'reloading';
    this.emitState(entry.info);
    try {
      const r = await this.request(project, 'app.restart', { appId: entry.info.appId, fullRestart: full, pause: false, reason: 'rift' });
      return { ok: r?.code === 0 || r?.code === undefined, message: r?.message };
    } finally {
      if (entry.info.state === 'reloading') entry.info.state = 'running';
      this.emitState(entry.info);
    }
  }

  async stop(project: string): Promise<void> {
    const entry = this.apps.get(project);
    if (!entry) return;
    entry.info.state = 'stopped';
    try {
      if (entry.info.appId) await this.request(project, 'app.stop', { appId: entry.info.appId }, 15_000);
    } catch {
      /* fall through to kill */
    }
    entry.proc.kill('SIGTERM');
    this.emitState(entry.info);
  }

  stopAll(): void {
    for (const e of this.apps.values()) e.proc.kill('SIGTERM');
  }

  private emitState(info: RunningApp): void {
    this.bus.publish('app.state', { ...info }, { project: info.project });
  }

  private log(project: string, text: string, error = false): void {
    for (const line of String(text).split('\n')) {
      if (line.trim()) this.bus.publish('app.log', { line: line.slice(0, 2000), error }, { project });
    }
  }
}
