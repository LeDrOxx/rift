import { spawn, type ChildProcess } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { WebSocket } from 'ws';
import type { Device } from '../devices.js';
import { TOOLS, toolEnv } from '../proc.js';
import { RpcError } from '../rpcError.js';
import { RunnerBase } from './base.js';
import { reactNativeFlavor } from './detect.js';
import { deviceTarget, freePort, terminateApp, validAppId } from './deviceApp.js';
import type { AppRunner, RunCaps, RunningApp, RunOpts } from './types.js';

type Flavor = 'bare' | 'expo';

interface Entry {
  info: RunningApp;
  device: Device;
  flavor: Flavor;
  port: number;
  metro?: ChildProcess;
  build?: ChildProcess;
}

const CAPS: RunCaps = { hotReload: false, restart: true, rebuild: true };

/** `@react-native-community/cli` major version, to pick flags that changed (run-android --device in 14). */
function rnCliMajor(project: string): number {
  try {
    const pkg = JSON.parse(readFileSync(join(project, 'node_modules/@react-native-community/cli/package.json'), 'utf8'));
    return parseInt(String(pkg.version), 10) || 0;
  } catch {
    return 0;
  }
}

/** The app id the CLIs print while installing, so Stop can close the app too. */
export function parseLaunchedAppId(line: string): string | undefined {
  const m =
    /Launching\s+"?([A-Za-z][\w-]*(?:\.[\w-]+)+)"?/.exec(line) ?? // run-ios
    /Starting: Intent \{[^}]*cmp=([A-Za-z][\w-]*(?:\.[\w-]+)+)\//.exec(line); // run-android
  return m?.[1];
}

/**
 * React Native, bare or Expo. Metro runs as a long-lived child on a localhost port, and the build
 * (`react-native run-*` / `expo run:*`) as a separate one-shot child with the bundler off. Fast
 * Refresh handles edits by itself; Reload asks Metro to reload the JS; Rebuild re-runs the build.
 */
export class ReactNativeRunner extends RunnerBase<Entry> implements AppRunner {
  readonly kind = 'react-native' as const;

  detect(project: string): boolean {
    return reactNativeFlavor(project) !== null;
  }

  configs() {
    return { configs: [] };
  }

  async run(project: string, device: Device, _opts: RunOpts = {}): Promise<RunningApp> {
    const flavor = reactNativeFlavor(project);
    if (!flavor) throw new RpcError('NOT_RUNNABLE', 'This project has no react-native or expo dependency');
    const existing = this.active(project);
    if (existing) {
      if (existing.device.id === device.id) return existing.info;
      await this.stop(project);
    }
    const ports = new Set([...this.apps.values()].filter((e) => e.metro && e.metro.exitCode === null).map((e) => e.port));
    const port = await freePort(8081, ports);
    const info: RunningApp = { project, kind: 'react-native', caps: { ...CAPS }, deviceId: device.id, state: 'starting', startedAt: Date.now() };
    const entry: Entry = { info, device, flavor, port };
    this.apps.set(project, entry);
    this.emitState(info);
    this.startMetro(entry);
    this.build(entry);
    return info;
  }

  private spawn(project: string, args: string[]): ChildProcess {
    // CI=1: no interactive prompts from either CLI (we have no TTY anyway).
    return spawn(TOOLS.npx, args, { cwd: project, env: { ...toolEnv(), CI: '1' }, stdio: ['ignore', 'pipe', 'pipe'] });
  }

  private startMetro(entry: Entry): void {
    const { project } = entry.info;
    const args =
      entry.flavor === 'expo'
        ? ['expo', 'start', '--dev-client', '--localhost', '--port', String(entry.port)]
        : ['react-native', 'start', '--host', '127.0.0.1', '--port', String(entry.port)];
    const metro = this.spawn(project, args);
    entry.metro = metro;
    this.pipe(project, metro, (line) => this.log(project, line), false);
    metro.on('exit', (code) => {
      if (entry.metro !== metro) return;
      entry.metro = undefined;
      if (entry.info.state === 'stopped') return;
      this.log(project, `Metro exited (${code ?? 'signal'})`, true);
      this.setState(entry.info, 'failed');
    });
  }

  /** Builds, installs and launches; Metro must already be starting. */
  private build(entry: Entry): Promise<boolean> {
    const { project } = entry.info;
    const d = entry.device;
    const target = deviceTarget(d);
    const port = String(entry.port);
    let args: string[];
    if (entry.flavor === 'expo') {
      args = ['expo', d.platform === 'ios' ? 'run:ios' : 'run:android', '--device', target, '--no-bundler', '--port', port];
    } else if (d.platform === 'ios') {
      args = ['react-native', 'run-ios', '--udid', target, '--no-packager', '--port', port];
    } else {
      args = ['react-native', 'run-android', rnCliMajor(project) >= 14 ? '--device' : '--deviceId', target, '--no-packager', '--port', port];
    }
    entry.build?.kill('SIGTERM');
    const build = this.spawn(project, args);
    entry.build = build;
    this.pipe(project, build, (line) => {
      const id = parseLaunchedAppId(line);
      if (id && validAppId(id)) entry.info.appId = id;
      this.log(project, line);
    });
    return new Promise((resolve) => {
      build.on('exit', (code) => {
        if (entry.build !== build) return resolve(false);
        entry.build = undefined;
        if (entry.info.state === 'stopped') return resolve(false);
        if (code === 0) {
          this.setState(entry.info, 'running');
          resolve(true);
        } else {
          this.log(project, `Build failed (exit ${code ?? 'signal'})`, true);
          this.setState(entry.info, 'failed');
          resolve(false);
        }
      });
    });
  }

  async reload(project: string, full = false): Promise<{ ok: boolean; message?: string }> {
    const entry = this.apps.get(project);
    if (!entry || entry.info.state !== 'running') throw new RpcError('NOT_RUNNING', 'The app is not running');
    if (full) {
      this.setState(entry.info, 'starting');
      const ok = await this.build(entry);
      return { ok, message: ok ? 'Rebuilt and reinstalled' : 'Build failed; see logs' };
    }
    this.setState(entry.info, 'reloading');
    try {
      await metroBroadcast(entry.port, 'reload');
      return { ok: true, message: 'JS reloaded' };
    } catch (e) {
      return { ok: false, message: `Metro did not take the reload: ${(e as Error).message}` };
    } finally {
      if ((entry.info.state as RunningApp['state']) === 'reloading') this.setState(entry.info, 'running');
    }
  }

  async stop(project: string): Promise<void> {
    const entry = this.apps.get(project);
    if (!entry) return;
    entry.info.state = 'stopped';
    entry.build?.kill('SIGTERM');
    entry.metro?.kill('SIGTERM');
    if (entry.info.appId) await terminateApp(entry.device, entry.info.appId).catch(() => undefined);
    this.emitState(entry.info);
  }

  stopAll(): void {
    for (const e of this.apps.values()) {
      e.build?.kill('SIGTERM');
      e.metro?.kill('SIGTERM');
    }
  }
}

/** Sends a broadcast (e.g. `reload`) to every app connected to Metro's message socket. */
export function metroBroadcast(port: number, method: string, timeoutMs = 5000): Promise<void> {
  return new Promise((resolve, reject) => {
    const ws = new WebSocket(`ws://127.0.0.1:${port}/message`);
    const t = setTimeout(() => {
      ws.terminate();
      reject(new Error('timed out'));
    }, timeoutMs);
    ws.on('open', () => {
      ws.send(JSON.stringify({ version: 2, method }), (err) => {
        clearTimeout(t);
        ws.close();
        if (err) reject(err);
        else resolve();
      });
    });
    ws.on('error', (err) => {
      clearTimeout(t);
      reject(err);
    });
  });
}
