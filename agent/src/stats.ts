import { spawn, type ChildProcess } from 'node:child_process';
import { existsSync, readdirSync, readFileSync } from 'node:fs';
import { cpus } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { RIFT_DIR } from './config.js';
import { IS_MAC, IS_WIN, killTree, run } from './proc.js';

export interface BatteryInfo {
  percent: number;
  charging: boolean;
  /** On mains power (charging, full, or holding charge). */
  plugged: boolean;
  minutesLeft?: number;
}
export type ThermalState = 'nominal' | 'fair' | 'serious' | 'critical';
export interface TempInfo {
  cpuC?: number;
  state?: ThermalState;
}
export interface SystemStatsSnapshot {
  battery: BatteryInfo | null;
  net: { rxBps: number; txBps: number } | null;
  /** Busy share of all cores since the previous sample, 0–100. */
  cpu: number | null;
  temp: TempInfo | null;
  ts: number;
}

// ---- parsers (exported for tests) ----------------------------------------------------------------

/** `pmset -g batt` → battery, or null on a Mac without one. */
export function parsePmset(out: string): BatteryInfo | null {
  const m = /(\d+)%;\s*([^;]+);\s*(?:(\d+):(\d+) remaining|\(no estimate\)|[^\n]*)/.exec(out);
  if (!m) return null;
  const status = m[2].trim().toLowerCase();
  const ac = /'AC Power'/.test(out);
  const charging = status === 'charging';
  const minutes = m[3] !== undefined ? Number(m[3]) * 60 + Number(m[4]) : undefined;
  return {
    percent: Number(m[1]),
    charging,
    plugged: ac || charging || status === 'charged' || status === 'finishing charge',
    // pmset says 0:00 remaining when full or on AC; only a real estimate on battery is useful.
    minutesLeft: !ac && minutes ? minutes : undefined,
  };
}

/**
 * `netstat -ibn` (macOS) → total received/sent bytes over real interfaces. Each interface is
 * counted once, from its `<Link#n>` row; loopback and inactive (`*`) interfaces are skipped.
 */
export function parseNetstatMac(out: string): { rx: number; tx: number } | null {
  let rx = 0;
  let tx = 0;
  let seen = false;
  for (const line of out.split('\n')) {
    const cols = line.trim().split(/\s+/);
    if (cols.length < 10 || !cols[2]?.startsWith('<Link#')) continue;
    const name = cols[0];
    if (name.startsWith('lo') || name.endsWith('*')) continue;
    // With an address column: Name Mtu Network Address Ipkts Ierrs Ibytes Opkts Oerrs Obytes Coll;
    // without one, every later column shifts left by one.
    const hasAddr = cols.length >= 11;
    const ib = Number(cols[hasAddr ? 6 : 5]);
    const ob = Number(cols[hasAddr ? 9 : 8]);
    if (!Number.isFinite(ib) || !Number.isFinite(ob)) continue;
    rx += ib;
    tx += ob;
    seen = true;
  }
  return seen ? { rx, tx } : null;
}

/** `/proc/net/dev` (Linux) → total received/sent bytes, without loopback. */
export function parseProcNetDev(out: string): { rx: number; tx: number } | null {
  let rx = 0;
  let tx = 0;
  let seen = false;
  for (const line of out.split('\n')) {
    const m = /^\s*([^:\s]+):\s*(.*)$/.exec(line);
    if (!m || m[1] === 'lo') continue;
    const f = m[2].trim().split(/\s+/).map(Number);
    if (f.length < 9) continue;
    rx += f[0];
    tx += f[8];
    seen = true;
  }
  return seen ? { rx, tx } : null;
}

/** `netstat -e` (Windows) → the "Bytes" row: received, sent. */
export function parseNetstatWin(out: string): { rx: number; tx: number } | null {
  const m = /^\s*Bytes\s+(\d+)\s+(\d+)/m.exec(out);
  return m ? { rx: Number(m[1]), tx: Number(m[2]) } : null;
}

/** Win32_Battery JSON → battery. BatteryStatus 2 = on AC; 6–9 = charging. */
export function parseWinBattery(json: string): BatteryInfo | null {
  try {
    const raw = JSON.parse(json);
    const b = Array.isArray(raw) ? raw[0] : raw;
    if (!b || typeof b.EstimatedChargeRemaining !== 'number') return null;
    const status = Number(b.BatteryStatus);
    const charging = status >= 6 && status <= 9;
    const mins = Number(b.EstimatedRunTime);
    return { percent: b.EstimatedChargeRemaining, charging, plugged: charging || status === 2 || status === 3, minutesLeft: !charging && status !== 2 && mins > 0 && mins < 71582788 ? mins : undefined };
  } catch {
    return null;
  }
}

/** One line from rift-sensors. */
export function parseSensorLine(line: string): TempInfo | null {
  try {
    const j = JSON.parse(line);
    const out: TempInfo = {};
    if (typeof j.cpuC === 'number' && j.cpuC > 0 && j.cpuC < 150) out.cpuC = Math.round(j.cpuC * 10) / 10;
    if (['nominal', 'fair', 'serious', 'critical'].includes(j.state)) out.state = j.state;
    return out.cpuC !== undefined || out.state ? out : null;
  } catch {
    return null;
  }
}

// ---- platform readers ------------------------------------------------------------------------------

async function readBattery(): Promise<BatteryInfo | null> {
  if (IS_MAC) {
    const r = await run('/usr/bin/pmset', ['-g', 'batt']).catch(() => undefined);
    return r?.code === 0 ? parsePmset(r.stdout) : null;
  }
  if (IS_WIN) {
    const r = await run('powershell.exe', ['-NoProfile', '-NonInteractive', '-Command', 'Get-CimInstance Win32_Battery | Select-Object EstimatedChargeRemaining,BatteryStatus,EstimatedRunTime | ConvertTo-Json -Compress']).catch(() => undefined);
    return r?.code === 0 && r.stdout.trim() ? parseWinBattery(r.stdout) : null;
  }
  try {
    const dir = '/sys/class/power_supply';
    const bat = readdirSync(dir).find((d) => d.startsWith('BAT'));
    if (!bat) return null;
    const percent = Number(readFileSync(join(dir, bat, 'capacity'), 'utf8').trim());
    const status = readFileSync(join(dir, bat, 'status'), 'utf8').trim().toLowerCase();
    return { percent, charging: status === 'charging', plugged: status !== 'discharging' };
  } catch {
    return null;
  }
}

async function readNetBytes(): Promise<{ rx: number; tx: number } | null> {
  if (IS_MAC) {
    const r = await run('/usr/sbin/netstat', ['-ibn']).catch(() => undefined);
    return r?.code === 0 ? parseNetstatMac(r.stdout) : null;
  }
  if (IS_WIN) {
    const r = await run('netstat.exe', ['-e']).catch(() => undefined);
    return r?.code === 0 ? parseNetstatWin(r.stdout) : null;
  }
  try {
    return parseProcNetDev(readFileSync('/proc/net/dev', 'utf8'));
  } catch {
    return null;
  }
}

function linuxTemp(): TempInfo | null {
  try {
    const base = '/sys/class/thermal';
    const zones = readdirSync(base).filter((z) => z.startsWith('thermal_zone'));
    const read = zones.map((z) => ({
      type: readFileSync(join(base, z, 'type'), 'utf8').trim().toLowerCase(),
      c: Number(readFileSync(join(base, z, 'temp'), 'utf8').trim()) / 1000,
    })).filter((z) => z.c > 0 && z.c < 150);
    const cpu = read.find((z) => /x86_pkg_temp|cpu|soc|k10temp|coretemp/.test(z.type)) ?? read.sort((a, b) => b.c - a.c)[0];
    return cpu ? { cpuC: Math.round(cpu.c * 10) / 10 } : null;
  } catch {
    return null;
  }
}

/** The one background build of the helper in a dev checkout (never retried this run). */
let helperBuild: Promise<unknown> | undefined;

/** Where the macOS sensor helper is: next to the packaged runtime, or built into ~/.rift/bin. */
function sensorHelper(): string | undefined {
  const here = dirname(fileURLToPath(import.meta.url));
  const candidates = [join(here, '..', 'bin', 'rift-sensors'), join(RIFT_DIR, 'bin', 'rift-sensors')];
  const found = candidates.find((p) => existsSync(p));
  if (found) return found;
  // Dev checkout: compile once with the Swift toolchain (Xcode or its command-line tools).
  const src = join(here, '..', 'native', 'rift-sensors.swift');
  if (helperBuild || !existsSync(src) || !existsSync('/usr/bin/swiftc')) return undefined;
  const out = join(RIFT_DIR, 'bin', 'rift-sensors');
  const arch = process.arch === 'arm64' ? 'arm64' : 'x86_64';
  helperBuild = run('/bin/mkdir', ['-p', join(RIFT_DIR, 'bin')])
    .then(() => run('/usr/bin/swiftc', ['-O', '-target', `${arch}-apple-macos13`, src, '-o', out], { timeout: 180_000 }))
    .catch(() => undefined);
  return undefined;
}

let winTempTried = false;

/**
 * Battery, network, CPU and temperature for the phone's home screen. Sampling only runs while
 * someone asks (the screen polls every couple of seconds) and stops 15 s after the last call.
 */
export class SystemStats {
  private timer?: NodeJS.Timeout;
  private lastCall = 0;
  private net: { rx: number; tx: number; at: number } | undefined;
  private snap: SystemStatsSnapshot = { battery: null, net: null, cpu: null, temp: null, ts: 0 };
  private cpuPrev?: { busy: number; total: number };
  private batteryAt = 0;
  private sensors?: ChildProcess;
  private sampling?: Promise<void>;

  async get(): Promise<SystemStatsSnapshot> {
    this.lastCall = Date.now();
    if (!this.timer) {
      this.timer = setInterval(() => {
        if (Date.now() - this.lastCall > 15_000) return this.stop();
        void this.sample();
      }, 2000);
      this.timer.unref();
      this.cpuPrev = undefined;
      this.snap.cpu = null;
      await this.sample();
    }
    return this.snap;
  }

  stop(): void {
    clearInterval(this.timer);
    this.timer = undefined;
    this.net = undefined;
    killTree(this.sensors);
    this.sensors = undefined;
  }

  private sample(): Promise<void> {
    this.sampling ??= this.doSample().finally(() => (this.sampling = undefined));
    return this.sampling;
  }

  private async doSample(): Promise<void> {
    const now = Date.now();
    const [bytes, battery] = await Promise.all([readNetBytes(), now - this.batteryAt > 30_000 ? readBattery() : Promise.resolve(undefined)]);
    if (battery !== undefined) {
      this.batteryAt = now;
      this.snap.battery = battery;
    }
    if (bytes) {
      const prev = this.net;
      this.net = { ...bytes, at: now };
      if (prev && now > prev.at) {
        const secs = (now - prev.at) / 1000;
        // Counters can reset (interface down/up): never report a negative rate.
        this.snap.net = { rxBps: Math.max(0, Math.round((bytes.rx - prev.rx) / secs)), txBps: Math.max(0, Math.round((bytes.tx - prev.tx) / secs)) };
      }
    }
    // CPU needs two samples: the first one only sets the baseline.
    const t = cpuTimes();
    if (this.cpuPrev) {
      const busy = t.busy - this.cpuPrev.busy;
      const total = t.total - this.cpuPrev.total;
      if (total > 0) this.snap.cpu = Math.round((busy / total) * 100);
    }
    this.cpuPrev = t;
    // Also picks the helper up once a background build of it finishes.
    if (IS_MAC && !this.sensors) this.startSensors();
    if (!IS_MAC && !IS_WIN) this.snap.temp = linuxTemp();
    if (IS_WIN && !winTempTried) {
      winTempTried = true;
      const r = await run('powershell.exe', ['-NoProfile', '-NonInteractive', '-Command', 'Get-CimInstance -Namespace root/wmi MSAcpi_ThermalZoneTemperature | Select-Object -First 1 -ExpandProperty CurrentTemperature']).catch(() => undefined);
      const k = Number(r?.stdout.trim());
      if (r?.code === 0 && k > 0) this.snap.temp = { cpuC: Math.round((k / 10 - 273.15) * 10) / 10 };
    }
    this.snap.ts = now;
  }

  private startSensors(): void {
    if (!IS_MAC || this.sensors) return;
    const helper = sensorHelper();
    if (!helper) return;
    const child = spawn(helper, ['2'], { stdio: ['pipe', 'pipe', 'ignore'] });
    this.sensors = child;
    let buf = '';
    child.stdout!.setEncoding('utf8');
    child.stdout!.on('data', (d: string) => {
      buf += d;
      let i: number;
      while ((i = buf.indexOf('\n')) >= 0) {
        const t = parseSensorLine(buf.slice(0, i));
        buf = buf.slice(i + 1);
        if (t) this.snap.temp = t;
      }
    });
    child.on('error', () => undefined);
    child.on('exit', () => {
      if (this.sensors === child) this.sensors = undefined;
    });
  }
}

function cpuTimes(): { busy: number; total: number } {
  let busy = 0;
  let total = 0;
  for (const c of cpus()) {
    const t = c.times;
    const sum = t.user + t.nice + t.sys + t.idle + t.irq;
    total += sum;
    busy += sum - t.idle;
  }
  return { busy, total };
}
