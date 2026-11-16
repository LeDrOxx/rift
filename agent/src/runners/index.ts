import type { Device } from '../devices.js';
import { RpcError } from '../rpcError.js';
import type { AppRunner, RunConfig, RunningApp, RunOpts } from './types.js';

export type { AppRunner, RunCaps, RunConfig, RunKind, RunningApp, AppState } from './types.js';

/**
 * Routes `app.*` to the runner for the project's kind. `runners` is in priority order: a Flutter
 * project with an ios/ folder is Flutter, not native iOS. Platform-specific runners (native iOS and
 * Android) are matched against the chosen device too.
 */
export class AppRunners {
  constructor(private runners: AppRunner[]) {}

  /** The runner that owns a running app for this project, if any. */
  private owner(project: string): AppRunner | undefined {
    const live = (s?: string) => s !== undefined && s !== 'stopped' && s !== 'failed';
    return this.runners.find((r) => live(r.get(project)?.state)) ?? this.runners.find((r) => r.get(project));
  }

  /** Runners that can handle this project, best first. */
  candidates(project: string): AppRunner[] {
    const all = this.runners.filter((r) => r.detect(project));
    // Only one family applies: the first match decides (flutter > react-native > native).
    const native = (k: string) => k === 'ios' || k === 'android';
    if (!all.length) return [];
    return native(all[0].kind) ? all.filter((r) => native(r.kind)) : [all[0]];
  }

  private pick(project: string, device?: Device): AppRunner {
    const c = this.candidates(project);
    if (!c.length) throw new RpcError('NOT_RUNNABLE', 'Rift can run Flutter, React Native and native iOS/Android projects; this is none of those');
    if (!device) return c[0];
    const r = c.find((x) => (x.kind !== 'ios' && x.kind !== 'android') || x.kind === device.platform);
    if (!r) throw new RpcError('WRONG_PLATFORM', `This project has no ${device.platform === 'ios' ? 'iOS' : 'Android'} app`);
    return r;
  }

  async configs(project: string, platform?: 'ios' | 'android'): Promise<{ configs: RunConfig[]; selected?: string }> {
    const c = this.candidates(project);
    const r = (platform && c.find((x) => x.kind === platform)) || c[0];
    return r ? r.configs(project) : { configs: [] };
  }

  async run(project: string, device: Device, opts: RunOpts = {}): Promise<RunningApp> {
    const r = this.pick(project, device);
    const other = this.owner(project);
    if (other && other !== r) await other.stop(project);
    return r.run(project, device, opts);
  }

  reload(project: string, full = false): Promise<{ ok: boolean; message?: string }> {
    const r = this.owner(project);
    if (!r) throw new RpcError('NOT_RUNNING', 'The app is not running');
    return r.reload(project, full);
  }

  async stop(project: string): Promise<void> {
    await this.owner(project)?.stop(project);
  }

  get(project: string): RunningApp | undefined {
    return this.owner(project)?.get(project);
  }

  /** Whether files Claude just changed should trigger an automatic reload of the running app. */
  wantsAutoReload(project: string, paths: string[]): boolean {
    const r = this.owner(project);
    return !!r && r.get(project)?.state === 'running' && !!r.wantsAutoReload?.(paths);
  }

  stopAll(): void {
    for (const r of this.runners) r.stopAll();
  }
}
