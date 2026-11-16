import { spawn, type ChildProcess } from 'node:child_process';
import type { Device } from '../devices.js';
import { toolEnv } from '../proc.js';
import { RpcError } from '../rpcError.js';
import { RunnerBase } from './base.js';
import { terminateApp } from './deviceApp.js';
import type { AppRunner, RunCaps, RunConfig, RunningApp, RunOpts } from './types.js';

export interface NativeEntry {
  info: RunningApp;
  device: Device;
  /** Child for the current build step (killed by Stop). */
  step?: ChildProcess;
  /** Long-lived child streaming the app's output (simctl --console-pty / logcat). */
  logs?: ChildProcess;
  /** Bumped by every run/reload/stop so a superseded pipeline stops quietly. */
  gen: number;
}

const CAPS: RunCaps = { hotReload: false, restart: true, rebuild: true };

class Superseded extends Error {}

/**
 * Native apps: build → install → launch, then stream the app's output. No hot reload: Relaunch
 * restarts the installed app, Rebuild runs the whole pipeline again.
 */
export abstract class NativeRunner extends RunnerBase<NativeEntry> implements AppRunner {
  abstract readonly kind: 'ios' | 'android';
  abstract detect(project: string): boolean;
  abstract configs(project: string): { configs: RunConfig[]; selected?: string } | Promise<{ configs: RunConfig[]; selected?: string }>;
  /** Builds and installs; returns the bundle / application id. */
  protected abstract buildAndInstall(entry: NativeEntry, config: string | undefined, gen: number): Promise<string>;
  /** Launches the installed app and returns the child that streams its output, if any. */
  protected abstract launch(entry: NativeEntry, gen: number): Promise<ChildProcess | undefined>;

  /** Resolves the configuration to use (validated against the discovered list) and remembers it. */
  protected async pickConfig(project: string, wanted: string | undefined): Promise<string | undefined> {
    const { configs, selected } = await this.configs(project);
    const name = wanted || selected;
    if (name && !configs.some((c) => c.name === name)) throw new RpcError('NO_CONFIG', `No configuration named "${name}"`);
    if (wanted !== undefined) this.picked.set(project, wanted);
    return name || undefined;
  }

  async run(project: string, device: Device, opts: RunOpts = {}): Promise<RunningApp> {
    if (device.platform !== this.kind) throw new RpcError('WRONG_PLATFORM', `Pick ${this.kind === 'ios' ? 'an iOS simulator' : 'an Android emulator'} for this app`);
    const config = await this.pickConfig(project, opts.config);
    const existing = this.active(project);
    if (existing) {
      if (existing.device.id === device.id && existing.info.config === config) return existing.info;
      await this.stop(project);
    }
    const info: RunningApp = { project, kind: this.kind, caps: { ...CAPS }, deviceId: device.id, config, state: 'starting', startedAt: Date.now() };
    const entry: NativeEntry = { info, device, gen: 0 };
    this.apps.set(project, entry);
    this.emitState(info);
    void this.pipeline(entry, true);
    return info;
  }

  /** Full = build + install + launch; otherwise relaunch only. Resolves true when the app is up. */
  private async pipeline(entry: NativeEntry, full: boolean): Promise<boolean> {
    const gen = ++entry.gen;
    const { project } = entry.info;
    try {
      if (full || !entry.info.appId) entry.info.appId = await this.buildAndInstall(entry, entry.info.config, gen);
      this.check(entry, gen);
      entry.logs?.kill('SIGTERM');
      const logs = await this.launch(entry, gen);
      this.check(entry, gen);
      entry.logs = logs;
      logs?.on('exit', () => {
        // The app quit or crashed on the device (not a relaunch / stop we started).
        if (entry.logs === logs && entry.gen === gen && entry.info.state === 'running') {
          this.log(project, 'The app exited');
          this.setState(entry.info, 'stopped');
        }
      });
      this.setState(entry.info, 'running');
      return true;
    } catch (e) {
      if (e instanceof Superseded) return false;
      this.log(project, (e as Error).message, true);
      this.setState(entry.info, 'failed');
      return false;
    }
  }

  private check(entry: NativeEntry, gen: number): void {
    if (entry.gen !== gen || entry.info.state === 'stopped') throw new Superseded();
  }

  /**
   * Runs one pipeline step as a child with output piped to the log (filtered by `keep`). Rejects on
   * a non-zero exit; stdout lines are also handed to `onLine` for parsing.
   */
  protected step(
    entry: NativeEntry,
    gen: number,
    cmd: string,
    args: string[],
    opts: { cwd?: string; env?: NodeJS.ProcessEnv; keep?: (line: string) => boolean; onLine?: (line: string) => void; what: string },
  ): Promise<void> {
    this.check(entry, gen);
    const { project } = entry.info;
    const child = spawn(cmd, args, { cwd: opts.cwd ?? project, env: { ...toolEnv(), ...opts.env }, stdio: ['ignore', 'pipe', 'pipe'] });
    entry.step = child;
    const tail: string[] = [];
    this.pipe(project, child, (line) => {
      opts.onLine?.(line);
      tail.push(line);
      if (tail.length > 30) tail.shift();
      if (!opts.keep || opts.keep(line)) this.log(project, line, /\berror\b/i.test(line));
    });
    return new Promise((resolve, reject) => {
      child.on('error', (err) => reject(new Error(`${opts.what}: ${err.message}`)));
      child.on('exit', (code) => {
        if (entry.step === child) entry.step = undefined;
        if (entry.gen !== gen || entry.info.state === 'stopped') return reject(new Superseded());
        if (code === 0) return resolve();
        // Filtered logs can hide the cause; show the last lines.
        if (opts.keep) for (const l of tail) if (!opts.keep(l)) this.log(project, l, true);
        reject(new Error(`${opts.what} failed (exit ${code ?? 'signal'})`));
      });
    });
  }

  async reload(project: string, full = false): Promise<{ ok: boolean; message?: string }> {
    const entry = this.apps.get(project);
    if (!entry || entry.info.state !== 'running') throw new RpcError('NOT_RUNNING', 'The app is not running');
    this.setState(entry.info, full ? 'starting' : 'reloading');
    const ok = await this.pipeline(entry, full);
    return { ok, message: ok ? (full ? 'Rebuilt and relaunched' : 'Relaunched') : 'Failed; see logs' };
  }

  async stop(project: string): Promise<void> {
    const entry = this.apps.get(project);
    if (!entry) return;
    entry.gen++;
    entry.info.state = 'stopped';
    entry.step?.kill('SIGTERM');
    entry.logs?.kill('SIGTERM');
    if (entry.info.appId) await terminateApp(entry.device, entry.info.appId).catch(() => undefined);
    this.emitState(entry.info);
  }

  stopAll(): void {
    for (const e of this.apps.values()) {
      e.step?.kill('SIGTERM');
      e.logs?.kill('SIGTERM');
    }
  }
}
