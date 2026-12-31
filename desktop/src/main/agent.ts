import { EventEmitter } from 'node:events';
import { existsSync } from 'node:fs';
import { adminRequest, health } from '../../../shared/agentLocal';
import type { AgentInfo, AgentState, Connection, RunningDevice } from '../common/api';
import { AgentInstaller } from './installer';

/** Listing devices starts a few processes, so it runs less often than the rest of the poll. */
const DEVICES_EVERY_MS = 15_000;
/** After this long a device that is still there is offered for shutdown again. */
const CLOSING_MS = 60_000;

/**
 * The agent as the app sees it: installed or not, running or not, plus `/status`. Polls while the
 * app runs (cheap: loopback `/healthz` and the admin socket) and emits 'change' on every
 * difference, which drives the tray icon and the dashboard.
 */
export class AgentController extends EventEmitter {
  readonly installer: AgentInstaller;
  private info: AgentInfo = { state: 'stopped' };
  private busy?: AgentState;
  private timer?: NodeJS.Timeout;
  private devices: RunningDevice[] = [];
  private devicesAt = 0;
  private closing = new Map<string, number>();

  constructor(bundle: string) {
    super();
    this.installer = new AgentInstaller(bundle);
  }

  get current(): AgentInfo {
    return this.info;
  }

  /** In a development build without a staged runtime, the agent comes from the checkout. */
  get dev(): boolean {
    return !this.installer.bundled;
  }

  startPolling(ms = 4000): void {
    clearInterval(this.timer);
    this.timer = setInterval(() => void this.refresh(), ms);
    void this.refresh();
  }

  stopPolling(): void {
    clearInterval(this.timer);
  }

  /** Running simulators and emulators. Older agents don't know the call: the list stays empty. */
  private async runningDevices(): Promise<RunningDevice[]> {
    // While one is shutting down, look on every poll so it leaves the menu promptly.
    if (this.closing.size || Date.now() - this.devicesAt >= DEVICES_EVERY_MS) {
      this.devicesAt = Date.now();
      this.devices = await adminRequest<RunningDevice[]>('/running-devices', {}, 10_000).catch(() => []);
      for (const [id, at] of this.closing) if (Date.now() - at > CLOSING_MS || !this.devices.some((d) => d.id === id)) this.closing.delete(id);
    }
    return this.devices.map((d) => ({ id: d.id, name: d.name, platform: d.platform, closing: this.closing.has(d.id) || undefined }));
  }

  /** The user is about to open the tray menu: bring its device list up to date. */
  async refreshDevices(): Promise<void> {
    if (Date.now() - this.devicesAt < 2000) return;
    this.devicesAt = 0;
    await this.refresh();
  }

  async shutdownDevice(id: string): Promise<void> {
    this.closing.set(id, Date.now());
    try {
      await this.refresh();
      await adminRequest('/running-devices/shutdown', { id }, 60_000);
    } catch (e) {
      this.closing.delete(id);
      throw e;
    } finally {
      this.devicesAt = 0;
      await this.refresh();
    }
  }

  async refresh(): Promise<AgentInfo> {
    const h = await health();
    let state: AgentState;
    if (this.busy) state = this.busy;
    else if (h.ok) state = 'running';
    else if (this.dev) state = 'dev';
    else state = this.installedSomewhere() ? 'stopped' : 'not-installed';
    let status: AgentInfo['status'];
    let phones: AgentInfo['phones'];
    let devices: AgentInfo['devices'];
    if (h.ok) {
      status = await adminRequest('/status', {}, 5000).catch(() => undefined);
      phones = phoneList(await adminRequest<Connection[]>('/connections', {}, 5000).catch(() => []));
      devices = await this.runningDevices();
    }
    const next: AgentInfo = { state, version: h.version, bundledVersion: this.installer.bundledVersion, status, phones, devices, error: this.info.error };
    if (JSON.stringify(next) !== JSON.stringify(this.info)) {
      this.info = next;
      this.emit('change', next);
    }
    return next;
  }

  private installedSomewhere(): boolean {
    const v = this.installer.bundledVersion;
    return this.installer.registered || (!!v && existsSync(this.installer.paths(v).cli));
  }

  /**
   * The launch-time install/check (`installer.ensure()`). While the agent isn't answering this
   * shows as 'starting', so the UI doesn't offer "Start Agent" in the middle of an install.
   */
  async ensureInstalled(): Promise<Awaited<ReturnType<AgentInstaller['ensure']>>> {
    const showBusy = !this.busy && !(await health()).ok;
    if (showBusy) {
      this.busy = 'starting';
      await this.refresh();
    }
    try {
      return await this.installer.ensure();
    } finally {
      if (showBusy && this.busy === 'starting') this.busy = undefined;
      await this.refresh();
    }
  }

  /** Runs one action with a transitional state shown meanwhile; errors end up in `info.error`. */
  async act(action: 'install' | 'start' | 'stop' | 'restart' | 'update'): Promise<AgentInfo> {
    this.busy = action === 'stop' ? 'stopping' : 'starting';
    this.info = { ...this.info, error: undefined };
    await this.refresh();
    try {
      if (action === 'install') await this.installer.ensure();
      else if (action === 'update') await this.installer.ensure({ upgrade: true });
      else if (action === 'start') {
        // Never installed (or the runtime was removed): install, which also starts it.
        if (!this.installer.registered && !this.dev) await this.installer.ensure();
        else await this.installer.start();
      } else if (action === 'stop') await this.installer.stop();
      else await this.installer.restart();
    } catch (e) {
      this.info = { ...this.info, error: (e as Error).message };
    } finally {
      this.busy = undefined;
    }
    const info = await this.refresh();
    this.emit('change', info);
    return info;
  }

  /** Claude turns that a stop or restart would end (running, starting or waiting for an answer). */
  async busySessions(): Promise<number> {
    const s = await adminRequest<{ running?: number; sessions?: number }>('/status', {}, 5000).catch(() => undefined);
    return s?.running ?? 0;
  }
}

/** Connected phones, one entry per device (a phone can hold more than one connection). */
function phoneList(conns: Connection[]): NonNullable<AgentInfo['phones']> {
  const byDevice = new Map<string, { name: string; viaTailnet: boolean }>();
  for (const c of conns) {
    // No device: a connection that never signed in (agents up to 0.3.13 list those too).
    if (c.client !== 'phone' || !c.deviceId) continue;
    byDevice.set(c.deviceId, { name: c.deviceName || 'Phone', viaTailnet: c.viaTailnet });
  }
  return [...byDevice.values()];
}
