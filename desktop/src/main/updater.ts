import { EventEmitter } from 'node:events';
import { app } from 'electron';
import type { UpdateState } from '../common/api';

/** Set at build time (`RIFT_UPDATE_URL=https://… npm run dist:mac`); empty means updates are off. */
declare const __UPDATE_URL__: string;

/**
 * App updates through electron-updater from a static HTTPS feed (latest-mac.yml / latest.yml
 * next to the installers). The agent runtime ships inside the app, so updating the app is how a
 * new agent arrives; restarting the agent onto it is asked separately (see main.ts).
 */
export class Updater extends EventEmitter {
  private st: UpdateState;
  private au?: import('electron-updater').AppUpdater;

  constructor() {
    super();
    const url = typeof __UPDATE_URL__ === 'string' ? __UPDATE_URL__ : '';
    if (!app.isPackaged) this.st = { state: 'disabled', reason: 'Development build' };
    else if (!url) this.st = { state: 'disabled', reason: 'This build has no update feed' };
    else this.st = { state: 'idle' };
  }

  get state(): UpdateState {
    return this.st;
  }

  private set(s: UpdateState): void {
    this.st = s;
    this.emit('change', s);
  }

  async init(): Promise<void> {
    if (this.st.state === 'disabled') return;
    const { autoUpdater } = await import('electron-updater');
    this.au = autoUpdater;
    autoUpdater.setFeedURL({ provider: 'generic', url: __UPDATE_URL__ });
    autoUpdater.autoDownload = true;
    autoUpdater.autoInstallOnAppQuit = true;
    autoUpdater.on('checking-for-update', () => this.set({ state: 'checking' }));
    autoUpdater.on('update-not-available', () => this.set({ state: 'none' }));
    autoUpdater.on('update-available', (i) => this.set({ state: 'available', version: i.version }));
    autoUpdater.on('download-progress', (p) => this.set({ state: 'downloading', version: (this.st as any).version ?? '', percent: Math.round(p.percent) }));
    autoUpdater.on('update-downloaded', (i) => this.set({ state: 'ready', version: i.version }));
    autoUpdater.on('error', (e) => this.set({ state: 'error', message: e?.message ?? String(e) }));
    void this.check();
    setInterval(() => void this.check(), 6 * 60 * 60 * 1000).unref();
  }

  async check(): Promise<UpdateState> {
    if (!this.au) return this.st;
    await this.au.checkForUpdates().catch((e) => this.set({ state: 'error', message: (e as Error).message }));
    return this.st;
  }

  /** Quits, installs and relaunches. The agent keeps running meanwhile (it's a separate service). */
  install(): void {
    this.au?.quitAndInstall(false, true);
  }
}
