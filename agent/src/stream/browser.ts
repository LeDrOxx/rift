import { spawn, type ChildProcess } from 'node:child_process';
import { EventEmitter } from 'node:events';
import { existsSync, mkdirSync } from 'node:fs';
import { join } from 'node:path';
import type { Readable, Writable } from 'node:stream';
import { RIFT_DIR } from '../config.js';
import { TOOLS, toolEnv } from '../proc.js';
import { RpcError } from '../rpcError.js';
import { CdpConnection } from './cdp.js';

export interface Viewport {
  width: number;
  height: number;
  /** Device pixel ratio. */
  dpr: number;
  /** Mobile emulation: mobile user agent, meta viewport, touch-first. */
  mobile: boolean;
}

export const VIEWPORT_PRESETS: Readonly<Record<string, Viewport>> = {
  phone: { width: 390, height: 844, dpr: 3, mobile: true },
  tablet: { width: 820, height: 1180, dpr: 2, mobile: true },
  laptop: { width: 1280, height: 800, dpr: 1, mobile: false },
  desktop: { width: 1440, height: 900, dpr: 1, mobile: false },
};
export const DEFAULT_VIEWPORT = VIEWPORT_PRESETS.laptop;
export const VIEWPORT_LIMITS = { minWidth: 240, maxWidth: 2560, minHeight: 240, maxHeight: 2560 };

const MOBILE_UA =
  'Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1';

const clampInt = (v: unknown, lo: number, hi: number, dflt: number) => {
  const n = Math.round(Number(v));
  return Number.isFinite(n) ? Math.min(hi, Math.max(lo, n)) : dflt;
};

/** A preset name (`phone`…) or `{width, height, dpr?, mobile?}`, clamped to sane bounds. */
export function normalizeViewport(v: unknown, base: Viewport = DEFAULT_VIEWPORT): Viewport {
  if (typeof v === 'string') {
    const p = VIEWPORT_PRESETS[v];
    if (!p) throw new RpcError('BAD_VIEWPORT', `Unknown size "${v}"`);
    return { ...p };
  }
  if (!v || typeof v !== 'object') return { ...base };
  const o = v as Record<string, unknown>;
  if (typeof o.preset === 'string') return normalizeViewport(o.preset);
  const L = VIEWPORT_LIMITS;
  const width = clampInt(o.width, L.minWidth, L.maxWidth, base.width);
  const height = clampInt(o.height, L.minHeight, L.maxHeight, base.height);
  const dpr = Math.min(4, Math.max(1, Number.isFinite(Number(o.dpr)) ? Number(o.dpr) : base.dpr));
  const mobile = typeof o.mobile === 'boolean' ? o.mobile : width < 768;
  return { width, height, dpr, mobile };
}

/** Pages may only go to the Mac's own dev servers unless the user opted in (`browserAnyUrl`). */
export function urlAllowed(url: string, any = false): boolean {
  let u: URL;
  try {
    u = new URL(url);
  } catch {
    return false;
  }
  if (url === 'about:blank') return true;
  if (u.protocol !== 'http:' && u.protocol !== 'https:') return false;
  if (any) return true;
  return u.hostname === 'localhost' || u.hostname === '127.0.0.1' || u.hostname === '[::1]' || u.hostname.endsWith('.localhost');
}

/** Bare `localhost:3000` / `:3000` / `/path` typed on the phone → a full URL. */
export function normalizeUrl(input: string, current?: string): string {
  const s = input.trim();
  if (/^:\d+/.test(s)) return `http://localhost${s}`;
  if (s.startsWith('/') && current && /^https?:/.test(current)) return new URL(s, current).toString();
  if (/^[a-z][a-z0-9+.-]*:/i.test(s) && !/^(localhost|127\.0\.0\.1)(:|$)/i.test(s)) return s;
  return `http://${s}`;
}

export interface Diagnostic {
  ts: number;
  kind: 'console' | 'exception' | 'log' | 'network';
  level: string;
  text: string;
  url?: string;
}

export interface BrowserState {
  project: string;
  url: string;
  title: string;
  canGoBack: boolean;
  loading: boolean;
  viewport: Viewport;
}

const MAX_DIAGNOSTICS = 500;

/**
 * One Chrome page (tab) per project. Emits:
 *  - 'state' (BrowserState) when the URL, title or viewport changes
 *  - 'viewport' (Viewport) so the video source can resize
 *  - 'frame' (screencast params) for the streaming source
 *  - 'closed'
 */
export class BrowserPage extends EventEmitter {
  url = 'about:blank';
  title = '';
  canGoBack = false;
  loading = false;
  private diagnostics: Diagnostic[] = [];
  private requests = new Map<string, string>(); // requestId -> url (for failures)
  private touches = new Map<number, { x: number; y: number }>();

  constructor(
    readonly project: string,
    readonly targetId: string,
    readonly sessionId: string,
    private cdp: CdpConnection,
    public viewport: Viewport,
  ) {
    super();
  }

  send<T = any>(method: string, params: Record<string, unknown> = {}, timeoutMs?: number): Promise<T> {
    return this.cdp.send<T>(method, params, this.sessionId, timeoutMs);
  }

  async init(): Promise<void> {
    await Promise.all([this.send('Page.enable'), this.send('Runtime.enable'), this.send('Log.enable'), this.send('Network.enable')]);
    await this.send('Emulation.setFocusEmulationEnabled', { enabled: true }).catch(() => undefined);
    await this.applyViewport();
  }

  state(): BrowserState {
    return { project: this.project, url: this.url, title: this.title, canGoBack: this.canGoBack, loading: this.loading, viewport: { ...this.viewport } };
  }

  private async applyViewport(): Promise<void> {
    const v = this.viewport;
    await this.send('Emulation.setDeviceMetricsOverride', {
      width: v.width,
      height: v.height,
      deviceScaleFactor: v.dpr,
      mobile: v.mobile,
      screenWidth: v.width,
      screenHeight: v.height,
    });
    // Touch stays on for every size, so a drag on the phone scrolls the page as it would on a touch screen.
    await this.send('Emulation.setTouchEmulationEnabled', { enabled: true, maxTouchPoints: 5 });
    await this.send('Emulation.setEmitTouchEventsForMouse', { enabled: false }).catch(() => undefined);
    await this.send('Emulation.setUserAgentOverride', v.mobile ? { userAgent: MOBILE_UA, platform: 'iPhone' } : { userAgent: '' }).catch(() => undefined);
  }

  async setViewport(v: Viewport): Promise<void> {
    this.viewport = { ...v };
    await this.applyViewport();
    this.emit('viewport', { ...this.viewport });
    this.emitState();
  }

  async navigate(url: string): Promise<void> {
    this.loading = true;
    this.emitState();
    const r = await this.send<{ errorText?: string }>('Page.navigate', { url });
    if (r.errorText) {
      this.loading = false;
      this.emitState();
      throw new RpcError('NAVIGATION_FAILED', `${r.errorText} (${url})`);
    }
  }

  async back(): Promise<void> {
    const h = await this.send<{ currentIndex: number; entries: Array<{ id: number }> }>('Page.getNavigationHistory');
    if (h.currentIndex > 0) await this.send('Page.navigateToHistoryEntry', { entryId: h.entries[h.currentIndex - 1].id });
  }

  async reload(): Promise<void> {
    await this.send('Page.reload', { ignoreCache: false });
  }

  async screenshot(): Promise<Buffer> {
    const r = await this.send<{ data: string }>('Page.captureScreenshot', { format: 'png' });
    return Buffer.from(r.data, 'base64');
  }

  console(clear = false): Diagnostic[] {
    const out = [...this.diagnostics];
    if (clear) this.diagnostics = [];
    return out;
  }

  // ------------------------------------------------------------------ input (normalised 0–1)

  touch(action: 'down' | 'move' | 'up' | 'cancel', nx: number, ny: number, pointer = 0): void {
    const x = nx * this.viewport.width;
    const y = ny * this.viewport.height;
    let type: string;
    if (action === 'down') {
      // A second finger is another touchStart carrying every active point.
      type = 'touchStart';
      this.touches.set(pointer, { x, y });
    } else if (action === 'move') {
      if (!this.touches.has(pointer)) return;
      this.touches.set(pointer, { x, y });
      type = 'touchMove';
    } else {
      this.touches.delete(pointer);
      type = action === 'cancel' ? 'touchCancel' : 'touchEnd';
    }
    const points = [...this.touches].map(([id, p]) => ({ x: p.x, y: p.y, id, radiusX: 4, radiusY: 4, force: 1 }));
    void this.send('Input.dispatchTouchEvent', { type, touchPoints: points }).catch(() => undefined);
  }

  text(text: string): void {
    void this.send('Input.insertText', { text }).catch(() => undefined);
  }

  key(key: string): void {
    const k = KEYS[key];
    if (!k) return;
    const base = { key: k.key, code: k.code, windowsVirtualKeyCode: k.vk, nativeVirtualKeyCode: k.vk };
    void (async () => {
      await this.send('Input.dispatchKeyEvent', { type: k.text ? 'keyDown' : 'rawKeyDown', ...base, ...(k.text ? { text: k.text, unmodifiedText: k.text } : {}) });
      await this.send('Input.dispatchKeyEvent', { type: 'keyUp', ...base });
    })().catch(() => undefined);
  }

  // ------------------------------------------------------------------ CDP events for this page

  onEvent(method: string, p: any): void {
    switch (method) {
      case 'Page.screencastFrame':
        this.emit('frame', p);
        break;
      case 'Page.frameNavigated':
        if (!p.frame?.parentId) {
          this.url = p.frame.url;
          void this.refreshHistory();
        }
        break;
      case 'Page.navigatedWithinDocument':
        if (p.url) {
          this.url = p.url;
          void this.refreshHistory();
        }
        break;
      case 'Page.frameStartedLoading':
        this.loading = true;
        this.emitState();
        break;
      case 'Page.loadEventFired':
      case 'Page.frameStoppedLoading':
        this.loading = false;
        void this.refreshTitle();
        break;
      case 'Runtime.consoleAPICalled': {
        const text = (p.args ?? []).map((a: any) => (a.value !== undefined ? (typeof a.value === 'string' ? a.value : JSON.stringify(a.value)) : (a.description ?? a.type))).join(' ');
        const frame = p.stackTrace?.callFrames?.[0];
        this.diag({ kind: 'console', level: p.type, text, url: frame ? `${frame.url}:${frame.lineNumber + 1}` : undefined });
        break;
      }
      case 'Runtime.exceptionThrown': {
        const d = p.exceptionDetails ?? {};
        this.diag({ kind: 'exception', level: 'error', text: d.exception?.description ?? d.text ?? 'Uncaught exception', url: d.url ? `${d.url}:${(d.lineNumber ?? 0) + 1}` : undefined });
        break;
      }
      case 'Log.entryAdded':
        this.diag({ kind: 'log', level: p.entry?.level ?? 'info', text: p.entry?.text ?? '', url: p.entry?.url });
        break;
      case 'Network.requestWillBeSent':
        this.requests.set(p.requestId, p.request?.url);
        if (this.requests.size > 1000) this.requests.delete(this.requests.keys().next().value!);
        break;
      case 'Network.responseReceived':
        if (p.response?.status >= 400) this.diag({ kind: 'network', level: 'error', text: `HTTP ${p.response.status} ${p.response.statusText ?? ''}`.trim(), url: p.response.url });
        break;
      case 'Network.loadingFailed':
        if (!p.canceled) this.diag({ kind: 'network', level: 'error', text: p.errorText ?? 'Request failed', url: this.requests.get(p.requestId) });
        break;
    }
  }

  private diag(d: Omit<Diagnostic, 'ts'>): void {
    this.diagnostics.push({ ts: Date.now(), ...d, text: d.text.slice(0, 4000) });
    if (this.diagnostics.length > MAX_DIAGNOSTICS) this.diagnostics.splice(0, this.diagnostics.length - MAX_DIAGNOSTICS);
  }

  private async refreshHistory(): Promise<void> {
    try {
      const h = await this.send<{ currentIndex: number }>('Page.getNavigationHistory');
      this.canGoBack = h.currentIndex > 0;
    } catch {
      /* page went away */
    }
    this.emitState();
  }

  private async refreshTitle(): Promise<void> {
    try {
      const r = await this.send<{ result: { value?: string } }>('Runtime.evaluate', { expression: 'document.title', returnByValue: true });
      this.title = String(r.result?.value ?? '');
    } catch {
      /* ignore */
    }
    this.emitState();
  }

  emitState(): void {
    this.emit('state', this.state());
  }
}

const KEYS: Record<string, { key: string; code: string; vk: number; text?: string }> = {
  enter: { key: 'Enter', code: 'Enter', vk: 13, text: '\r' },
  backspace: { key: 'Backspace', code: 'Backspace', vk: 8 },
  tab: { key: 'Tab', code: 'Tab', vk: 9 },
  escape: { key: 'Escape', code: 'Escape', vk: 27 },
  delete: { key: 'Delete', code: 'Delete', vk: 46 },
  space: { key: ' ', code: 'Space', vk: 32, text: ' ' },
  left: { key: 'ArrowLeft', code: 'ArrowLeft', vk: 37 },
  up: { key: 'ArrowUp', code: 'ArrowUp', vk: 38 },
  right: { key: 'ArrowRight', code: 'ArrowRight', vk: 39 },
  down: { key: 'ArrowDown', code: 'ArrowDown', vk: 40 },
};

/**
 * Rift's own headless Chrome (separate profile under ~/.rift, so dev logins persist and the
 * user's browser is untouched). Controlled over the debugging pipe: no port is opened. One page
 * per project; pages stay alive when you switch projects.
 */
export class ChromeBrowser extends EventEmitter {
  private proc?: ChildProcess;
  private cdp?: CdpConnection;
  private starting?: Promise<CdpConnection>;
  private pages = new Map<string, BrowserPage>(); // project -> page
  private opening = new Map<string, Promise<BrowserPage>>();

  static available(): boolean {
    return existsSync(TOOLS.chrome);
  }

  private launch(): Promise<CdpConnection> {
    if (this.cdp && !this.cdp.isClosed) return Promise.resolve(this.cdp);
    if (this.starting) return this.starting;
    this.starting = (async () => {
      if (!ChromeBrowser.available()) throw new RpcError('NO_CHROME', 'Google Chrome is not installed (set RIFT_CHROME to its binary)');
      const profile = join(RIFT_DIR, 'chrome-profile');
      mkdirSync(profile, { recursive: true, mode: 0o700 });
      const args = [
        '--headless',
        '--remote-debugging-pipe',
        `--user-data-dir=${profile}`,
        '--no-first-run',
        '--no-default-browser-check',
        '--disable-features=Translate,MediaRouter',
        '--hide-scrollbars',
        '--mute-audio',
        'about:blank',
      ];
      const proc = spawn(TOOLS.chrome, args, { env: toolEnv(), windowsHide: true, stdio: ['ignore', 'ignore', 'pipe', 'pipe', 'pipe'] });
      this.proc = proc;
      let stderr = '';
      proc.stderr!.setEncoding('utf8');
      proc.stderr!.on('data', (d: string) => (stderr = (stderr + d).slice(-4000)));
      const cdp = new CdpConnection(proc.stdio[3] as Writable, proc.stdio[4] as Readable);
      cdp.on('event', (method: string, params: any, sessionId?: string) => this.onEvent(method, params, sessionId));
      cdp.on('close', () => this.onClosed(cdp));
      proc.on('exit', (code) => {
        if (code) console.error(`[browser] chrome exited with ${code}: ${stderr.trim().split('\n').slice(-3).join(' | ')}`);
        cdp.close();
      });
      try {
        // A first start on a slow or busy machine can take well over 10 s.
        await cdp.send('Browser.getVersion', {}, undefined, 40_000);
      } catch (e) {
        proc.kill('SIGKILL');
        throw new RpcError('NO_CHROME', `Chrome did not start: ${stderr.trim().split('\n').pop() || (e as Error).message}`);
      }
      await cdp.send('Target.setDiscoverTargets', { discover: true });
      this.cdp = cdp;
      return cdp;
    })().finally(() => (this.starting = undefined));
    return this.starting;
  }

  /** The project's page, created (and Chrome started) on first use. */
  page(project: string, viewport?: Viewport): Promise<BrowserPage> {
    const existing = this.pages.get(project);
    if (existing) return Promise.resolve(existing);
    const pending = this.opening.get(project);
    if (pending) return pending;
    const p = (async () => {
      const cdp = await this.launch();
      const { targetId } = await cdp.send<{ targetId: string }>('Target.createTarget', { url: 'about:blank' });
      const { sessionId } = await cdp.send<{ sessionId: string }>('Target.attachToTarget', { targetId, flatten: true });
      const page = new BrowserPage(project, targetId, sessionId, cdp, viewport ?? { ...DEFAULT_VIEWPORT });
      this.pages.set(project, page);
      page.on('state', (s: BrowserState) => this.emit('state', s));
      await page.init();
      return page;
    })().finally(() => this.opening.delete(project));
    this.opening.set(project, p);
    return p;
  }

  get(project: string): BrowserPage | undefined {
    return this.pages.get(project);
  }

  async close(project: string): Promise<void> {
    const page = this.pages.get(project);
    if (!page) return;
    this.pages.delete(project);
    page.emit('closed');
    await this.cdp?.send('Target.closeTarget', { targetId: page.targetId }).catch(() => undefined);
  }

  private onEvent(method: string, params: any, sessionId?: string): void {
    if (sessionId) {
      for (const p of this.pages.values()) if (p.sessionId === sessionId) return p.onEvent(method, params);
      return;
    }
    if (method === 'Target.targetInfoChanged') {
      const info = params.targetInfo;
      for (const p of this.pages.values()) {
        if (p.targetId === info?.targetId && info.title !== undefined && info.title !== p.title && !/^https?:\/\//.test(info.title)) {
          p.title = info.title;
          p.emitState();
        }
      }
    } else if (method === 'Target.targetDestroyed' || method === 'Target.detachedFromTarget') {
      for (const [project, p] of this.pages) {
        if (p.targetId === params.targetId || p.sessionId === params.sessionId) {
          this.pages.delete(project);
          p.emit('closed');
        }
      }
    }
  }

  private onClosed(cdp: CdpConnection): void {
    if (this.cdp !== cdp) return;
    this.cdp = undefined;
    this.proc = undefined;
    for (const p of this.pages.values()) p.emit('closed');
    this.pages.clear();
  }

  async shutdown(): Promise<void> {
    const proc = this.proc;
    if (this.cdp) await this.cdp.send('Browser.close', {}, undefined, 3000).catch(() => undefined);
    this.cdp?.close();
    if (proc && proc.exitCode === null) proc.kill('SIGTERM');
  }
}
