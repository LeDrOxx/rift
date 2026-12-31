import { spawn } from 'node:child_process';
import { EventEmitter } from 'node:events';
import { existsSync, statSync } from 'node:fs';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { IS_MAC, run, runOk, TOOLS, toolEnv } from './proc.js';
import { RpcError } from './rpcError.js';

export interface Device {
  /** Simulator UDID, AVD name (when shut down) or adb serial (when running). */
  id: string;
  platform: 'ios' | 'android';
  name: string;
  state: 'booted' | 'booting' | 'shutdown';
  os?: string;
  /** For Android: the AVD name behind a running emulator serial. */
  avd?: string;
  /** For Android when running: adb serial (emulator-5554). */
  serial?: string;
}

function mtime(path: string): number {
  try {
    return statSync(path).mtimeMs;
  } catch {
    return 0;
  }
}

/** When an iOS simulator last booted or shut down: CoreSimulator rewrites its device.plist. */
const iosLastUsed = (udid: string) => mtime(join(homedir(), 'Library/Developer/CoreSimulator/Devices', udid, 'device.plist'));

/** When an Android emulator last ran: the emulator rewrites emulator-user.ini in the AVD folder. */
function androidLastUsed(avd: string): number {
  const dir = join(process.env.ANDROID_AVD_HOME || join(homedir(), '.android/avd'), `${avd}.avd`);
  return mtime(join(dir, 'emulator-user.ini')) || mtime(dir);
}

const running = (d: Device) => d.state !== 'shutdown';
/** Running first, then most recently used. */
const byRecency = (used: Map<string, number>) => (a: Device, b: Device) => Number(running(b)) - Number(running(a)) || (used.get(b.id) ?? 0) - (used.get(a.id) ?? 0);

export async function listIos(): Promise<Device[]> {
  if (!IS_MAC) return [];
  const out = await run(TOOLS.xcrun, ['simctl', 'list', 'devices', 'available', '-j']);
  if (out.code !== 0) return [];
  const json = JSON.parse(out.stdout) as { devices: Record<string, Array<{ udid: string; name: string; state: string }>> };
  const res: Device[] = [];
  for (const [runtime, devs] of Object.entries(json.devices)) {
    const m = /SimRuntime\.(iOS|watchOS|tvOS|xrOS)-(\d+)-(\d+)/.exec(runtime);
    if (!m || m[1] !== 'iOS') continue;
    for (const d of devs) {
      res.push({
        id: d.udid,
        platform: 'ios',
        name: d.name,
        os: `iOS ${m[2]}.${m[3]}`,
        state: d.state === 'Booted' ? 'booted' : d.state === 'Booting' ? 'booting' : 'shutdown',
      });
    }
  }
  return res.sort(byRecency(new Map(res.map((d) => [d.id, iosLastUsed(d.id)]))));
}

/**
 * The short list for the device picker, the same rule for every platform: the devices that are
 * running, or, when none of that platform is, just the one used most recently (for iOS, the most
 * recent iPhone), so starting your usual device stays one tap away. Expects each platform's
 * devices sorted running-first, then most recently used (as listIos/listAndroid return them).
 */
export function pickerDevices(all: Device[]): Device[] {
  const res: Device[] = [];
  for (const platform of ['ios', 'android'] as const) {
    const mine = all.filter((d) => d.platform === platform);
    const live = mine.filter(running);
    if (live.length) res.push(...live);
    else {
      const usual = (platform === 'ios' && mine.find((d) => d.name.startsWith('iPhone'))) || mine[0];
      if (usual) res.push(usual);
    }
  }
  return res;
}

/** Serial -> AVD name for running emulators. */
async function runningEmulators(): Promise<Map<string, string>> {
  const res = new Map<string, string>();
  const out = await run(TOOLS.adb, ['devices']);
  const serials = out.stdout
    .split('\n')
    .map((l) => l.trim().split(/\s+/))
    .filter((p) => p[0]?.startsWith('emulator-') && p[1] === 'device')
    .map((p) => p[0]);
  await Promise.all(
    serials.map(async (s) => {
      const r = await run(TOOLS.adb, ['-s', s, 'emu', 'avd', 'name']);
      const name = r.stdout.split('\n')[0]?.trim();
      if (name) res.set(s, name);
    }),
  );
  return res;
}

const emulatorDevice = (serial: string, avd: string): Device => ({ id: serial, serial, avd, platform: 'android', name: avd.replace(/_/g, ' '), state: 'booted' });

export async function listAndroid(): Promise<Device[]> {
  const [avds, live] = await Promise.all([run(TOOLS.emulator, ['-list-avds']), runningEmulators()]);
  const names = avds.stdout.split('\n').map((s) => s.trim()).filter((s) => s && !s.startsWith('INFO'));
  const bySerial = [...live.entries()];
  const res: Device[] = names.map((avd) => {
    const r = bySerial.find(([, n]) => n === avd);
    return r
      ? emulatorDevice(r[0], avd)
      : { id: avd, avd, platform: 'android' as const, name: avd.replace(/_/g, ' '), state: 'shutdown' as const };
  });
  return res.sort(byRecency(new Map(res.map((d) => [d.id, androidLastUsed(d.avd!)]))));
}

/** Lists, boots and shuts down simulators/emulators. Emits `change` after state transitions. */
export class Devices extends EventEmitter {
  private booting = new Set<string>();

  /** Short list by default (see [pickerDevices]); `all` lists every simulator and emulator. */
  async list(opts: { all?: boolean } = {}): Promise<Device[]> {
    const [ios, android] = await Promise.all([listIos().catch(() => []), listAndroid().catch(() => [])]);
    const res = [...ios, ...android].map((d) => (this.booting.has(d.id) && d.state !== 'booted' ? { ...d, state: 'booting' as const } : d));
    return opts.all ? res : pickerDevices(res);
  }

  /**
   * Only what is running now, for Rift Desktop's menu bar. Polled in the background, so it skips the
   * slow AVD listing and never calls a tool that isn't set up (xcrun would pop up an install dialog).
   */
  async running(): Promise<Device[]> {
    const [ios, android] = await Promise.all([
      existsSync(join(homedir(), 'Library/Developer/CoreSimulator/Devices')) ? listIos().catch(() => []) : [],
      existsSync(TOOLS.adb) ? runningEmulators().catch(() => new Map<string, string>()) : new Map<string, string>(),
    ]);
    return [...ios.filter(running), ...[...android].map(([serial, avd]) => emulatorDevice(serial, avd))];
  }

  async find(id: string): Promise<Device> {
    const d = (await this.list({ all: true })).find((x) => x.id === id || x.avd === id || x.serial === id);
    if (!d) throw new RpcError('NOT_FOUND', `No device ${id}`);
    return d;
  }

  async boot(id: string, opts: { headless?: boolean } = {}): Promise<Device> {
    const d = await this.find(id);
    if (d.state === 'booted') return d;
    this.booting.add(d.id);
    this.emit('change');
    try {
      if (d.platform === 'ios') {
        await run(TOOLS.xcrun, ['simctl', 'boot', d.id]);
        await runOk(TOOLS.xcrun, ['simctl', 'bootstatus', d.id, '-b'], { timeout: 180_000 });
        if (!opts.headless) await run('/usr/bin/open', ['-g', '-a', 'Simulator']);
        return await this.find(d.id);
      }
      const args = ['-avd', d.avd!, '-no-audio', '-no-boot-anim'];
      if (opts.headless !== false) args.push('-no-window');
      const child = spawn(TOOLS.emulator, args, { detached: true, stdio: 'ignore', env: toolEnv(), windowsHide: true });
      child.unref();
      const serial = await this.waitForAvd(d.avd!, 180_000);
      await runOk(TOOLS.adb, ['-s', serial, 'wait-for-device', 'shell', 'while [ -z "$(getprop sys.boot_completed)" ]; do sleep 1; done'], { timeout: 240_000 });
      return await this.find(serial);
    } finally {
      this.booting.delete(d.id);
      this.emit('change');
    }
  }

  private async waitForAvd(avd: string, timeoutMs: number): Promise<string> {
    const end = Date.now() + timeoutMs;
    while (Date.now() < end) {
      for (const [serial, name] of await runningEmulators()) if (name === avd) return serial;
      await new Promise((r) => setTimeout(r, 1500));
    }
    throw new RpcError('TIMEOUT', `Emulator ${avd} did not start`);
  }

  async shutdown(id: string): Promise<void> {
    const d = await this.find(id);
    if (d.state !== 'booted') return;
    if (d.platform === 'ios') await run(TOOLS.xcrun, ['simctl', 'shutdown', d.id]);
    else await run(TOOLS.adb, ['-s', d.serial!, 'emu', 'kill']);
    this.emit('change');
  }
}
