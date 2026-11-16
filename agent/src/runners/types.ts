import type { Device } from '../devices.js';

export type RunKind = 'flutter' | 'react-native' | 'ios' | 'android';
export type AppState = 'starting' | 'running' | 'reloading' | 'stopped' | 'failed';

/** What the run bar can offer for a running app. */
export interface RunCaps {
  /** Stateful hot reload (Flutter). */
  hotReload: boolean;
  /** Restart without rebuilding: Flutter hot restart, RN JS reload, native relaunch. */
  restart: boolean;
  /** Rebuild and reinstall the native app. */
  rebuild: boolean;
}

export interface RunningApp {
  project: string;
  kind: RunKind;
  caps: RunCaps;
  deviceId: string;
  appId?: string;
  state: AppState;
  /** Run configuration name (launch.json config, Xcode scheme, ...), if one was used. */
  config?: string;
  dtdUri?: string;
  vmServiceUri?: string;
  startedAt: number;
}

/** A run configuration as the app shows it. Flutter returns its launch.json fields too. */
export interface RunConfig {
  name: string;
  detail?: string;
}

export interface RunOpts {
  release?: boolean;
  /** Configuration name; omitted = last picked (or first); '' = none. */
  config?: string;
}

/** `reload(full=false)` = the light action (hot reload / JS reload / relaunch); `full` = the heavy one. */
export interface AppRunner {
  readonly kind: RunKind;
  detect(project: string): boolean;
  configs(project: string): { configs: RunConfig[]; selected?: string } | Promise<{ configs: RunConfig[]; selected?: string }>;
  run(project: string, device: Device, opts?: RunOpts): Promise<RunningApp>;
  reload(project: string, full?: boolean): Promise<{ ok: boolean; message?: string }>;
  stop(project: string): Promise<void>;
  get(project: string): RunningApp | undefined;
  stopAll(): void;
  /** Whether a change to these files should trigger an automatic reload. */
  wantsAutoReload?(paths: string[]): boolean;
}
