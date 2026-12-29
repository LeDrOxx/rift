import { readdirSync } from 'node:fs';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { buildHelper, nativeFile } from './nativeHelper.js';
import { IS_MAC, IS_WIN, run } from './proc.js';
import { RpcError } from './rpcError.js';

/** Built-in computer controls: the same buttons on every system that can do them. */
export const CONTROLS = ['lock', 'displayOff', 'sleep', 'volume', 'volumeUp', 'volumeDown', 'mute', 'openApp', 'openUrl', 'restart', 'shutdown'] as const;
export type ControlId = (typeof CONTROLS)[number];

/** After these, Rift can't reach the computer until someone wakes it or signs in: always confirmed. */
export const ALWAYS_CONFIRM: ReadonlySet<ControlId> = new Set(['sleep', 'restart', 'shutdown']);

/** Change something by a step, so every tap counts, even while the last one is still at work. */
export const STEPPED: ReadonlySet<ControlId> = new Set(['volumeUp', 'volumeDown']);
/** Percent per tap. */
export const VOLUME_STEP = 10;

export interface ControlCommand {
  file: string;
  args: string[];
  /** The program's exit code says nothing (explorer.exe returns 1 even when it worked). */
  ignoreExit?: boolean;
}

export interface ControlPaths {
  /** rift-control (macOS). */
  helper: string;
  /** rift-control.ps1 (Windows). */
  script: string;
  systemRoot: string;
}

/** What `mute` prints when it's done, on every system (rift-control.ps1 too). */
export const MUTED = 'Muted';
export const UNMUTED = 'Sound on';
const NO_VOLUME = "Rift can't change the volume of this sound output";

/** Validates what a control acts on: a volume, an app or a web address. '' for the others. */
export function normalizeControlArg(control: ControlId, arg: unknown): string {
  switch (control) {
    case 'volume': {
      const n = typeof arg === 'string' && arg.trim() ? Number(arg) : arg;
      if (!Number.isInteger(n) || (n as number) < 0 || (n as number) > 100) throw new RpcError('BAD_ACTION', 'Pick a volume from 0 to 100');
      return String(n);
    }
    case 'openApp': {
      const s = typeof arg === 'string' ? arg.trim() : '';
      if (!s || s.length > 300 || /[\x00-\x1f"]/.test(s)) throw new RpcError('BAD_ACTION', 'Pick an app to open');
      return s;
    }
    case 'openUrl': {
      let u: URL | undefined;
      try {
        u = new URL(String(arg ?? '').trim());
      } catch {
        /* handled below */
      }
      if (!u || (u.protocol !== 'http:' && u.protocol !== 'https:')) throw new RpcError('BAD_ACTION', 'Enter a web address that starts with http:// or https://');
      return u.href;
    }
    default:
      return '';
  }
}

/**
 * The command for a control as an argv, or undefined where the system can't do it. `mute` takes
 * 'on' or 'off' as its `arg`, and switches without one. `volumeUp` and `volumeDown` take how much to
 * change (one step without it) and print the new volume.
 */
export function controlCommand(platform: NodeJS.Platform, control: ControlId, arg: string, paths: ControlPaths): ControlCommand | undefined {
  if (platform === 'darwin') {
    const osa = (...lines: string[]): ControlCommand => ({ file: '/usr/bin/osascript', args: lines.flatMap((l) => ['-e', l]) });
    switch (control) {
      case 'lock': return { file: paths.helper, args: ['lock'] };
      case 'displayOff': return { file: '/usr/bin/pmset', args: ['displaysleepnow'] };
      case 'sleep': return { file: '/usr/bin/pmset', args: ['sleepnow'] };
      // `arg` is 0-100 here (normalizeControlArg), the only value that goes into an AppleScript.
      case 'volume': return osa(`set volume output volume ${Number(arg)}${Number(arg) > 0 ? ' without output muted' : ''}`);
      // Up also turns the sound on, like the key on the keyboard; down leaves mute as it is.
      case 'volumeUp':
      case 'volumeDown': {
        const by = Number(arg) || VOLUME_STEP;
        return osa(
          'set s to get volume settings',
          'set v to output volume of s',
          `if v is missing value then error "${NO_VOLUME}"`,
          ...(control === 'volumeUp'
            ? [`set v to v + ${by}`, 'if v > 100 then set v to 100', 'set volume output volume v without output muted']
            : [`set v to v - ${by}`, 'if v < 0 then set v to 0', 'set volume output volume v output muted (output muted of s)']),
          'return output volume of (get volume settings)',
        );
      }
      case 'mute':
        return osa(
          `set volume output muted ${arg === 'on' ? 'true' : arg === 'off' ? 'false' : '(not (output muted of (get volume settings)))'}`,
          `if output muted of (get volume settings) then return "${MUTED}"`,
          `return "${UNMUTED}"`,
        );
      case 'openApp': return { file: '/usr/bin/open', args: ['-a', arg] };
      case 'openUrl': return { file: '/usr/bin/open', args: [arg] };
      case 'restart': return osa('tell application "System Events" to restart');
      case 'shutdown': return osa('tell application "System Events" to shut down');
    }
  }
  if (platform === 'win32') {
    const sys = (exe: string) => `${paths.systemRoot}\\System32\\${exe}`;
    const ps = (...args: string[]): ControlCommand => ({
      file: sys('WindowsPowerShell\\v1.0\\powershell.exe'),
      args: ['-NoLogo', '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', paths.script, '-Action', ...args],
    });
    switch (control) {
      case 'lock': return { file: sys('rundll32.exe'), args: ['user32.dll,LockWorkStation'] };
      case 'displayOff': return ps('display-off');
      case 'sleep': return ps('sleep');
      case 'volume': return ps('volume', '-Value', arg);
      case 'volumeUp': return ps('volume-up', '-Value', String(Number(arg) || VOLUME_STEP));
      case 'volumeDown': return ps('volume-down', '-Value', String(Number(arg) || VOLUME_STEP));
      case 'mute': return ps('mute', '-Set', arg === 'on' || arg === 'off' ? arg : 'toggle');
      case 'openApp': return { file: `${paths.systemRoot}\\explorer.exe`, args: [`shell:AppsFolder\\${arg}`], ignoreExit: true };
      case 'openUrl': return { file: sys('rundll32.exe'), args: ['url.dll,FileProtocolHandler', arg] };
      // A few seconds' notice, so Rift can still answer the phone.
      case 'restart': return { file: sys('shutdown.exe'), args: ['/r', '/t', '5'] };
      case 'shutdown': return { file: sys('shutdown.exe'), args: ['/s', '/t', '5'] };
    }
  }
  if (platform === 'linux') {
    switch (control) {
      case 'lock': return { file: 'loginctl', args: ['lock-session'] };
      case 'sleep': return { file: 'systemctl', args: ['suspend'] };
      case 'openUrl': return { file: 'xdg-open', args: [arg] };
      case 'restart': return { file: 'systemctl', args: ['reboot'] };
      case 'shutdown': return { file: 'systemctl', args: ['poweroff'] };
    }
  }
  return undefined;
}

const PATHS: ControlPaths = { helper: '', script: nativeFile('rift-control.ps1'), systemRoot: process.env.SystemRoot ?? 'C:\\Windows' };

/** The command for this computer; on a Mac it finds (or, in a dev checkout, builds) the helper. */
export async function resolveControl(control: ControlId, arg: string): Promise<ControlCommand> {
  const helper = IS_MAC && control === 'lock' ? await buildHelper('rift-control') : '';
  if (helper === undefined) throw new RpcError('UNSUPPORTED', "Rift's helper for this control is missing. Reinstall Rift.");
  const cmd = controlCommand(process.platform, control, arg, { ...PATHS, helper });
  if (!cmd) throw new RpcError('UNSUPPORTED', "This computer can't do that");
  return cmd;
}

/** Controls this computer supports. Restart and shut down drop out on a Mac that refused Rift permission for them. */
export async function availableControls(): Promise<ControlId[]> {
  const all = CONTROLS.filter((c) => controlCommand(process.platform, c, '0', PATHS));
  if (!IS_MAC) return all;
  const helper = await buildHelper('rift-control');
  const automate = helper ? await run(helper, ['can-automate'], { timeout: 5000 }).catch(() => undefined) : undefined;
  return all.filter((c) => (c === 'lock' ? !!helper : c === 'restart' || c === 'shutdown' ? automate?.code === 0 : true));
}

export interface AppEntry {
  /** What `openApp` takes: the app's name on a Mac, its AppUserModelID on Windows. */
  id: string;
  name: string;
}

/** Apps installed on the computer, for the "Open app" picker. */
export async function listApps(): Promise<AppEntry[]> {
  const byName = (a: AppEntry, b: AppEntry) => a.name.localeCompare(b.name);
  if (IS_MAC) {
    const names = new Set<string>();
    for (const dir of ['/Applications', '/Applications/Utilities', '/System/Applications', '/System/Applications/Utilities', join(homedir(), 'Applications')]) {
      try {
        for (const f of readdirSync(dir)) if (f.endsWith('.app') && !f.startsWith('.')) names.add(f.slice(0, -4));
      } catch {
        /* no such folder */
      }
    }
    return [...names].map((name) => ({ id: name, name })).sort(byName);
  }
  if (IS_WIN) {
    const r = await run('powershell.exe', ['-NoProfile', '-NonInteractive', '-Command', '[Console]::OutputEncoding = [Text.Encoding]::UTF8; ConvertTo-Json -Compress @(Get-StartApps | Select-Object Name,AppID)'], { timeout: 20_000 }).catch(() => undefined);
    return parseStartApps(r?.stdout ?? '').sort(byName);
  }
  return [];
}

/** `Get-StartApps | ConvertTo-Json`: an array, or a single object when there is one app. */
export function parseStartApps(json: string): AppEntry[] {
  try {
    const j = JSON.parse(json);
    return (Array.isArray(j) ? j : [j]).filter((a) => typeof a?.Name === 'string' && typeof a?.AppID === 'string').map((a) => ({ id: a.AppID, name: a.Name }));
  } catch {
    return [];
  }
}

/** The user's Apple Shortcuts by name (macOS). */
export async function listShortcuts(): Promise<string[]> {
  if (!IS_MAC) return [];
  const r = await run('/usr/bin/shortcuts', ['list'], { timeout: 15_000 }).catch(() => undefined);
  return r?.code === 0 ? r.stdout.split('\n').map((l) => l.trim()).filter(Boolean) : [];
}
