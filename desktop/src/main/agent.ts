import { EventEmitter } from 'node:events';
import { existsSync } from 'node:fs';
import { adminRequest, health } from '../../../shared/agentLocal';
import type { AgentInfo, AgentState, Connection } from '../common/api';
import { AgentInstaller } from './installer';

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

  async refresh(): Promise<AgentInfo> {
    const h = await health();
    let state: AgentState;
    if (this.busy) state = this.busy;
    else if (h.ok) state = 'running';
    else if (this.dev) state = 'dev';
    else state = this.installedSomewhere() ? 'stopped' : 'not-installed';
    let status: AgentInfo['status'];
    let phones: AgentInfo['phones'];
    if (h.ok) {
      status = await adminRequest('/status', {}, 5000).catch(() => undefined);
      phones = phoneList(await adminRequest<Connection[]>('/connections', {}, 5000).catch(() => []));
    }
    const next: AgentInfo = { state, version: h.version, bundledVersion: this.installer.bundledVersion, status, phones, error: this.info.error };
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
    if (c.client !== 'phone') continue;
    byDevice.set(c.deviceId ?? c.id, { name: c.deviceName || 'Phone', viaTailnet: c.viaTailnet });
  }
  return [...byDevice.values()];
}
