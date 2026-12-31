import { createServer, type IncomingMessage, type Server, type ServerResponse } from 'node:http';
import { existsSync, rmSync, chmodSync } from 'node:fs';
import { basename, join } from 'node:path';
import { randomUUID } from 'node:crypto';
import { WebSocketServer, type WebSocket } from 'ws';
import type { DatabaseSync } from 'node:sqlite';
import { Actions } from './actions.js';
import { normalizeScriptPath, readScriptFile } from './scriptFile.js';
import { Auth } from './auth.js';
import { hostname as osHostname } from 'node:os';
import { addAllowedRoot, adminEndpoint, AGENT_VERSION, MAX_TURNS_LIMIT, PERMISSION_MODES, PREVIEW_MODES, PROTOCOL_VERSION, RIFT_DIR, saveConfig, type RiftConfig } from './config.js';
import { listApps, listShortcuts } from './controls.js';
import { Devices } from './devices.js';
import { EventBus, type RiftEvent } from './events.js';
import { AppRunners } from './runners/index.js';
import { FlutterRunner } from './runners/flutter.js';
import { ReactNativeRunner } from './runners/reactNative.js';
import { IosRunner } from './runners/ios.js';
import { AndroidRunner } from './runners/android.js';
import * as git from './git.js';
import * as gitOps from './gitOps.js';
import { riftMcpServer } from './mcpTools.js';
import type { NtfyNotifier } from './notify.js';
import { Projects } from './projects.js';
import { QuotaGuard } from './quota.js';
import { RpcError } from './rpcError.js';
import { ServiceRunner, rankOf } from './services.js';
import { SessionManager, attachmentRef, type TranscriptPage } from './sessions.js';
import { ChromeBrowser, normalizeUrl, normalizeViewport, urlAllowed, VIEWPORT_PRESETS, type BrowserPage, type BrowserState } from './stream/browser.js';
import { BrowserSource } from './stream/browserSource.js';
import { IdbSource } from './stream/idbSource.js';
import { ScrcpySource } from './stream/scrcpySource.js';
import { loopback, SELF_TEST_PAGE, type PreviewCheckResult } from './stream/selfTest.js';
import { StreamManager, tailscaleIp } from './stream/manager.js';
import { UsageTracker } from './usage.js';
import type { InputEvent, Quality } from './stream/source.js';
import { readAccount, tailscaleInfo, type AccountSummary } from './system.js';
import { pairLink } from './pairing.js';
import { claudeAvailable } from './claudeBin.js';
import { ProjectWatcher } from './watcher.js';
import { FileIconService } from './fileIcons.js';
import { homeDir, isWithin } from './paths.js';
import { assertHostPath, assertReadablePath, browseHost, makeFolder, readHostFile } from './hostFiles.js';
import { readChunk, readRaw } from './fileRaw.js';
import { SystemStats } from './stats.js';
import { loadPty, Terminals, type TerminalSink } from './terminal.js';

export { AGENT_VERSION };
const MAX_WATCHERS = 5;
/** How long a widget tap waits for the result before it answers "running" (Android gives it 10 s). */
const WIDGET_WAIT_MS = 6_000;
/** The longest it may wait for a running action to end. */
const WIDGET_MAX_WAIT_S = 25;
/** Browser "project" key for the preview self-test page; never a real path, never published. */
const SELF_TEST = '\u0000rift-self-test';

interface Conn {
  id: string;
  ws: WebSocket;
  /** 'phone' (Rift app), 'vscode' (Rift extension), 'jetbrains' (Rift JetBrains plugin) or 'desktop' (Rift Desktop's chat window). */
  client: 'phone' | 'vscode' | 'jetbrains' | 'desktop';
  deviceId?: string;
  deviceName?: string;
  foreground: boolean;
  alive: boolean;
  connectedAt: number;
  /** Tailscale login `tailscale serve` vouched for; undefined for direct loopback connections. */
  login?: string;
  /** Round trip of the last WebSocket ping, in ms. */
  rttMs?: number;
  pingAt?: number;
}

type Handler = (params: any, conn: Conn) => Promise<unknown> | unknown;

/** How long a connection may stay open without signing in (pairing takes a few seconds). */
const SIGN_IN_MS = 60_000;

export class RiftServer {
  readonly bus: EventBus;
  readonly auth: Auth;
  readonly projects: Projects;
  readonly quota: QuotaGuard;
  readonly sessions: SessionManager;
  readonly devices = new Devices();
  readonly runner: AppRunners;
  readonly services: ServiceRunner;
  readonly actions: Actions;
  readonly browser = new ChromeBrowser();
  readonly streams: StreamManager;
  readonly usage: UsageTracker;
  private conns = new Map<string, Conn>();
  private readonly startedAt = Date.now();
  private watchers = new Map<string, ProjectWatcher>();
  private closed = false;
  private fileIcons = new FileIconService();
  private stats = new SystemStats();
  private terminals: Terminals;
  private http?: Server;
  private admin?: Server;
  private account?: AccountSummary;
  private failedAuth = new Map<string, { n: number; until: number }>();
  private handlers: Record<string, Handler>;

  constructor(private db: DatabaseSync, private cfg: RiftConfig, private notifier: NtfyNotifier) {
    this.bus = new EventBus(db);
    this.auth = new Auth(db);
    this.projects = new Projects(db, cfg);
    this.terminals = new Terminals((cwd) => this.projects.assertSessionDir(cwd));
    // Loads node-pty early so `hello` can list the `terminal` capability.
    void loadPty().then((m) => (terminalAvailable = !!m));
    this.quota = new QuotaGuard(db, this.bus, notifier);
    this.sessions = new SessionManager(db, cfg, this.bus, this.quota, notifier);
    this.runner = new AppRunners([new FlutterRunner(this.bus), new ReactNativeRunner(this.bus), new IosRunner(this.bus), new AndroidRunner(this.bus)]);
    this.services = new ServiceRunner(this.bus);
    this.actions = new Actions({ db, bus: this.bus, notifier, resolveCwd: (cwd) => this.projects.assertSessionDir(cwd), watched: () => this.phoneLooking() });
    // A dev server came up: load it if the project's page is blank, shows an error, or shows a
    // lower-ranked service (e.g. the API's JSON before the frontend finished starting).
    this.services.onUrl = (project, svc) => {
      const page = this.browser.get(project);
      if (!page || !svc.url) return;
      const blank = page.url === 'about:blank' || page.url.startsWith('chrome-error:');
      const showing = blank ? undefined : this.services.serviceAt(project, page.url);
      if (blank || (showing && showing.name !== svc.name && rankOf(svc) > rankOf(showing))) void page.navigate(svc.url).catch(() => undefined);
    };
    this.browser.on('state', (st: BrowserState) => st.project !== SELF_TEST && this.bus.publish('browser.state', st, { project: st.project }));
    this.streams = new StreamManager(this.bus);
    this.usage = new UsageTracker(
      () => this.sessions.liveSessions().find((x) => x.liveQuery)?.liveQuery,
      (u) => this.bus.publish('usage.updated', u),
    );
    // Fresh numbers after every Claude turn (and whenever the plan limit state changes).
    this.bus.on('event', (ev: RiftEvent) => {
      if (ev.type === 'turn.result' || ev.type === 'quota.state') setTimeout(() => void this.usage.get(true), 1500);
    });
    this.sessions.mcpServer = riftMcpServer({
      devices: this.devices,
      runner: this.runner,
      streams: this.streams,
      bus: this.bus,
      services: this.services,
      actions: this.actions,
      openBrowser: (project, opts) => this.openBrowser(project, opts),
      browserPage: (project) => this.browser.get(project),
    });
    this.sessions.hooks.onTurnEnd = (s, changed) => this.autoReload(s.project, changed);
    this.devices.on('change', () => void this.publishDevices(true));
    // Pushes are for when you're away from the desk: only an iPhone with Rift on screen suppresses
    // them (VS Code being open on the Mac says nothing about where you are).
    notifier.phoneActive = () => this.phoneLooking();
    this.bus.on('event', (ev: RiftEvent) => this.fanout(ev));
    this.handlers = this.buildHandlers();
  }

  private lastDevices = '';

  /** Publishes `devices.changed` when the list differs from the last one sent (always if `force`). */
  private async publishDevices(force = false): Promise<void> {
    const list = await this.devices.list().catch(() => undefined);
    if (!list) return;
    const key = JSON.stringify(list);
    if (!force && key === this.lastDevices) return;
    this.lastDevices = key;
    this.bus.publish('devices.changed', list);
  }

  // ---------------------------------------------------------------------------------------------
  // lifecycle

  async listen(): Promise<void> {
    this.http = createServer((req, res) => {
      if (req.url === '/healthz') {
        res.writeHead(200, { 'content-type': 'application/json' });
        res.end(JSON.stringify({ ok: true, version: AGENT_VERSION, protocol: PROTOCOL_VERSION }));
        return;
      }
      if ((req.url === '/actions/run' || req.url === '/actions/state') && req.method === 'POST') {
        void this.widgetCall(req.url === '/actions/run' ? 'run' : 'state', req, res);
        return;
      }
      res.writeHead(404).end();
    });
    const wss = new WebSocketServer({
      noServer: true,
      maxPayload: 16 * 1024 * 1024,
      // Transcripts shrink to about a third. Small messages (typing, streamed text) go as they are,
      // and no compression state is kept between messages.
      perMessageDeflate: { threshold: 2048, zlibDeflateOptions: { level: 3 }, serverNoContextTakeover: true, clientNoContextTakeover: true },
    });
    this.http.on('upgrade', (req, socket, head) => {
      if (req.url !== '/ws' || !this.tailnetIdentityOk(req)) {
        socket.write('HTTP/1.1 403 Forbidden\r\n\r\n');
        socket.destroy();
        return;
      }
      wss.handleUpgrade(req, socket, head, (ws) => this.onConnection(ws, req));
    });
    // Bound to loopback only: reachable from the phone solely through `tailscale serve`.
    await new Promise<void>((res) => this.http!.listen(this.cfg.port, '127.0.0.1', res));
    setInterval(() => this.heartbeat(), 20_000).unref();
    // Simulators booted or shut down outside Rift (Xcode, VS Code, Simulator.app) show up on their own.
    setInterval(() => {
      if (this.conns.size) void this.publishDevices();
    }, 5_000).unref();
    await this.listenAdmin();
    this.checkAccount();
    if (this.cfg.connectors && process.env.RIFT_SKIP_ACCOUNT !== '1') void this.sessions.connectors.refresh();
  }

  private accountCheck?: Promise<void>;
  private accountCheckedAt = 0;

  /** Reads the Claude account in the background (no tokens). Rechecked while it isn't ready. */
  private checkAccount(): void {
    if (process.env.RIFT_SKIP_ACCOUNT === '1' || this.accountCheck || !claudeAvailable()) return;
    if (Date.now() - this.accountCheckedAt < 30_000) return;
    this.accountCheckedAt = Date.now();
    this.accountCheck = readAccount(process.cwd())
      .then((a) => {
        this.account = a;
        if (!a.ok) console.error('[rift] account check:', a.error);
      })
      .finally(() => (this.accountCheck = undefined));
  }

  /**
   * Whether chat can run: `missing` (no Claude Code on this computer), `signed-out` (not signed in
   * to a Claude subscription) or `ready`. `unknown` while the first check runs. Devices, previews
   * and services work either way.
   */
  private claudeStatus(): 'ready' | 'missing' | 'signed-out' | 'unknown' {
    if (!claudeAvailable()) return 'missing';
    if (process.env.RIFT_SKIP_ACCOUNT === '1') return 'ready';
    if (!this.account?.ok) this.checkAccount();
    if (!this.account) return 'unknown';
    return this.account.ok ? 'ready' : 'signed-out';
  }

  /** If configured, require that tailscale serve identified the request as the owner's login. */
  private tailnetIdentityOk(req: IncomingMessage): boolean {
    if (!this.cfg.tailscaleLogin) return true;
    const login = req.headers['tailscale-user-login'];
    const isLocal = !req.headers['x-forwarded-for'] && !login; // direct loopback (CLI tests)
    return isLocal || login === this.cfg.tailscaleLogin;
  }

  /** A phone has Rift open right now. */
  private phoneLooking(): boolean {
    return [...this.conns.values()].some((c) => c.deviceId && c.client === 'phone' && !c.deviceName?.startsWith('VS Code') && c.foreground);
  }

  async close(): Promise<void> {
    this.closed = true;
    this.terminals.closeAll();
    this.stats.stop();
    this.sessions.closeAll();
    this.runner.stopAll();
    this.services.stopAll();
    this.actions.stopAll();
    await this.streams.shutdown();
    await this.browser.shutdown();
    for (const w of this.watchers.values()) w.stop();
    for (const c of this.conns.values()) c.ws.close();
    this.http?.close();
    this.admin?.close();
  }

  // ---------------------------------------------------------------------------------------------
  // connections

  private onConnection(ws: WebSocket, req: IncomingMessage): void {
    const login = req.headers['tailscale-user-login'];
    const conn: Conn = { id: randomUUID(), ws, client: 'phone', foreground: true, alive: true, connectedAt: Date.now(), login: typeof login === 'string' ? login : undefined };
    const ip = String(req.headers['x-forwarded-for'] ?? req.socket.remoteAddress ?? 'local');
    this.conns.set(conn.id, conn);
    ws.on('pong', () => {
      conn.alive = true;
      if (conn.pingAt) conn.rttMs = Date.now() - conn.pingAt;
    });
    // A first round trip right away, so a freshly paired phone shows its latency without waiting 20 s.
    conn.pingAt = Date.now();
    ws.ping();
    ws.on('close', () => {
      this.conns.delete(conn.id);
      this.terminals.detach(conn.id);
      this.streams.disconnectPeer(conn.id);
    });
    ws.on('message', async (raw) => {
      let msg: any;
      try {
        msg = JSON.parse(String(raw));
      } catch {
        return this.send(conn, { jsonrpc: '2.0', id: null, error: { code: 'PARSE', message: 'Bad JSON' } });
      }
      const { id, method, params } = msg ?? {};
      try {
        const result = await this.dispatch(conn, ip, String(method), params ?? {});
        if (id !== undefined) this.send(conn, { jsonrpc: '2.0', id, result: result ?? null });
      } catch (e) {
        const err = e instanceof RpcError ? e : new RpcError('INTERNAL', (e as Error).message ?? String(e));
        if (!(e instanceof RpcError)) console.error(`[rpc] ${method}:`, e);
        if (id !== undefined) this.send(conn, { jsonrpc: '2.0', id, error: { code: err.code, message: err.message, data: err.data } });
      }
    });
  }

  private async dispatch(conn: Conn, ip: string, method: string, params: any): Promise<unknown> {
    if (method === 'hello') return this.hello(conn, ip, params);
    if (method === 'pair.claim') {
      this.throttle(ip);
      const r = this.auth.claim(String(params.code ?? ''), String(params.deviceName ?? 'iPhone'));
      if (!r) {
        this.failed(ip);
        throw new RpcError('BAD_CODE', 'Pairing code is invalid or expired. Show a new pairing code in the Rift desktop app and scan it again.');
      }
      return r;
    }
    if (!conn.deviceId) throw new RpcError('UNAUTHENTICATED', 'Say hello with a device token first');
    const h = this.handlers[method];
    if (!h) throw new RpcError('NO_METHOD', `Unknown method ${method}`);
    return h(params, conn);
  }

  /**
   * The phone's home screen widget, which can't keep a WebSocket open: `POST /actions/run {id}`, and
   * `POST /actions/state {id?,wait?}` to follow what still runs. Takes the widget token only, runs
   * only actions marked for the widget that don't ask first, and tells nothing about any other.
   * Needing an Authorization header also keeps web pages from calling it (no CORS answer).
   */
  private async widgetCall(what: 'run' | 'state', req: IncomingMessage, res: ServerResponse): Promise<void> {
    const reply = (status: number, body: unknown) => {
      if (res.headersSent) return;
      res.writeHead(status, { 'content-type': 'application/json', connection: 'close' });
      res.end(JSON.stringify(body));
    };
    // Counted apart from the app's own attempts: a widget left over from an old pairing must not
    // lock its phone out of pairing again.
    const ip = `widget:${String(req.headers['x-forwarded-for'] ?? req.socket.remoteAddress ?? 'local')}`;
    try {
      if (!this.tailnetIdentityOk(req)) return reply(403, { code: 'FORBIDDEN', message: 'Not allowed' });
      this.throttle(ip);
      if (!this.auth.verifyWidget(/^Bearer (\S+)$/.exec(req.headers.authorization ?? '')?.[1])) {
        this.failed(ip);
        return reply(401, { code: 'BAD_TOKEN', message: 'Open Rift to reconnect the widget' });
      }
      let body = '';
      for await (const chunk of req) {
        body += chunk;
        if (body.length > 4096) return reply(413, { code: 'TOO_LARGE', message: 'Request too large' });
      }
      let id: unknown, wait: unknown;
      try {
        ({ id, wait } = JSON.parse(body) ?? {});
      } catch {
        return reply(400, { code: 'PARSE', message: 'Bad JSON' });
      }
      if (what === 'state') {
        const shown = () => this.actions.all().filter((a) => a.widget && !a.draft);
        const followed = shown().find((a) => a.id === id);
        if (followed && typeof wait === 'number' && wait > 0) await this.actions.settled(followed.id, Math.min(wait, WIDGET_MAX_WAIT_S) * 1000);
        return reply(200, { runs: Object.fromEntries(shown().map((a) => [a.id, a.run?.state ?? null])) });
      }
      const a = this.actions.run(id, { viaWidget: true });
      const run = await this.actions.settled(a.id, WIDGET_WAIT_MS);
      reply(200, { state: run?.state ?? 'running', ...(run?.state === 'done' && run.result ? { result: run.result } : {}) });
    } catch (e) {
      const status = e instanceof RpcError ? ({ RATE_LIMITED: 429, NOT_FOUND: 404 }[e.code] ?? 403) : 500;
      reply(status, { code: e instanceof RpcError ? e.code : 'INTERNAL', message: e instanceof RpcError ? e.message : 'Something went wrong' });
    }
  }

  private async hello(conn: Conn, ip: string, p: any) {
    if (p.protocolVersion !== PROTOCOL_VERSION) {
      throw new RpcError('PROTOCOL', `Rift app speaks protocol ${p.protocolVersion}, agent speaks ${PROTOCOL_VERSION}. Update the older one.`);
    }
    if (p.token === undefined) return { paired: false, agentVersion: AGENT_VERSION, protocolVersion: PROTOCOL_VERSION, host: hostInfo(), capabilities: capabilities(), claude: this.claudeStatus() };
    this.throttle(ip);
    const dev = this.auth.verify(p.token);
    if (!dev) {
      this.failed(ip);
      throw new RpcError('BAD_TOKEN', 'This phone is not paired (or was revoked). Scan a new QR code.');
    }
    conn.deviceId = dev.id;
    conn.deviceName = dev.name;
    conn.client =
      p.client === 'jetbrains' || dev.name.startsWith('JetBrains')
        ? 'jetbrains'
        : p.client === 'vscode' || dev.name.startsWith('VS Code')
          ? 'vscode'
          : p.client === 'desktop' || dev.name.startsWith('Rift Desktop')
            ? 'desktop'
            : 'phone';
    // Replay what this phone missed while disconnected (durable events only), for the chats it has
    // open when it names them: the others are read from their transcript once opened.
    const replaySessions = Array.isArray(p.replaySessions) ? p.replaySessions.slice(0, 50).map(String) : undefined;
    const missed = typeof p.lastSeq === 'number' && p.lastSeq >= 0 ? this.bus.since(p.lastSeq, 2000, replaySessions) : [];
    setImmediate(() => missed.forEach((ev) => this.send(conn, { jsonrpc: '2.0', method: 'event', params: ev })));
    return {
      paired: true,
      deviceId: dev.id,
      agentVersion: AGENT_VERSION,
      protocolVersion: PROTOCOL_VERSION,
      host: hostInfo(true),
      capabilities: capabilities(),
      claude: this.claudeStatus(),
      lastSeq: this.bus.lastSeq(),
      replaying: missed.length,
      quota: this.quota.get(),
      account: this.account,
      settings: this.publicSettings(),
      // Lets the app keep connecting by IP if the Mac's Tailscale address ever changes.
      tailscaleIp: await tailscaleIp(),
    };
  }

  private throttle(ip: string): void {
    const f = this.failedAuth.get(ip);
    if (f && f.until > Date.now()) throw new RpcError('RATE_LIMITED', 'Too many failed attempts, wait a minute');
  }

  private failed(ip: string): void {
    const f = this.failedAuth.get(ip) ?? { n: 0, until: 0 };
    f.n++;
    if (f.n >= 5) {
      f.until = Date.now() + 60_000;
      f.n = 0;
    }
    this.failedAuth.set(ip, f);
  }

  private termSink(conn: Conn): TerminalSink {
    return (m) => this.send(conn, { jsonrpc: '2.0', ...m });
  }

  private send(conn: Conn, msg: unknown): void {
    if (conn.ws.readyState === conn.ws.OPEN) conn.ws.send(JSON.stringify(msg));
  }

  private fanout(ev: RiftEvent): void {
    const payload = JSON.stringify({ jsonrpc: '2.0', method: 'event', params: ev });
    for (const c of this.conns.values()) if (c.deviceId && c.ws.readyState === c.ws.OPEN) c.ws.send(payload);
  }

  /** Connections that said hello with a valid token (the others may be abandoned, or still pairing). */
  private signedIn(): Conn[] {
    return [...this.conns.values()].filter((c) => c.deviceId);
  }

  private heartbeat(): void {
    for (const c of this.conns.values()) {
      // Never signed in: a connection its client gave up on, or not a client of ours.
      if (!c.alive || (!c.deviceId && Date.now() - c.connectedAt > SIGN_IN_MS)) {
        c.ws.terminate();
        continue;
      }
      c.alive = false;
      c.pingAt = Date.now();
      c.ws.ping();
    }
  }

  // ---------------------------------------------------------------------------------------------
  // helpers

  private project(p: any): string {
    return this.projects.assertAllowed(String(p.project ?? ''));
  }

  /** A project, or the home folder for free chats (session methods only). */
  private sessionDir(p: any): string {
    return this.projects.assertSessionDir(String(p.project ?? ''));
  }

  /**
   * Publishes `changes.updated` while the project changes. Safe to call often: it restarts a watcher
   * that was evicted, failed, or was lost when the agent restarted.
   */
  private async watch(project: string): Promise<void> {
    const current = this.watchers.get(project);
    if (current) {
      // Most recently used last, so eviction takes the project nobody looks at.
      this.watchers.delete(project);
      this.watchers.set(project, current);
      return;
    }
    const gitDirs = await git.externalGitDirs(project).catch(() => []);
    if (this.closed || this.watchers.has(project)) return;
    if (this.watchers.size >= MAX_WATCHERS) {
      const [oldest, w] = this.watchers.entries().next().value!;
      w.stop();
      this.watchers.delete(oldest);
    }
    const w: ProjectWatcher = new ProjectWatcher(
      project,
      async (refs) => {
        const [files, branch] = await Promise.all([git.status(project).catch(() => null), git.currentBranch(project).catch(() => null)]);
        if (files) this.bus.publish('changes.updated', { files, refs, branch }, { project });
      },
      {
        gitDirs,
        onError: () => {
          if (this.watchers.get(project) === w) this.watchers.delete(project);
        },
      },
    );
    try {
      w.start();
      this.watchers.set(project, w);
    } catch (e) {
      w.stop();
      console.error(`Can't watch ${project}: ${(e as Error).message}`);
    }
  }

  private async autoReload(project: string, changed: git.ChangedFile[]): Promise<void> {
    if (!this.cfg.autoHotReload) return;
    if (!this.runner.wantsAutoReload(project, changed.map((f) => f.path))) return;
    const r = await this.runner.reload(project, false).catch((e) => ({ ok: false, message: (e as Error).message }));
    this.bus.publish('app.reloaded', { auto: true, ...r }, { project });
  }

  private publicSettings() {
    return {
      permissionMode: this.cfg.permissionMode,
      autoHotReload: this.cfg.autoHotReload,
      notifications: this.cfg.notifications,
      ntfyTopic: this.cfg.ntfyTopic,
      ntfyServer: this.cfg.ntfyServer,
      allowedRoots: this.cfg.allowedRoots,
      previewMode: this.cfg.previewMode ?? null,
      maxTurns: this.cfg.maxTurns,
      subagents: !!this.cfg.subagents,
      browserAvailable: ChromeBrowser.available(),
    };
  }

  /**
   * Opens (or reuses) the project's Chrome page, optionally navigates it, and streams it. With no
   * URL, a blank page goes to the project's running dev server.
   */
  async openBrowser(project: string, opts: { url?: string; viewport?: unknown; quality?: Quality; restart?: boolean } = {}): Promise<BrowserState> {
    const page = await this.browser.page(project, opts.viewport !== undefined ? normalizeViewport(opts.viewport) : undefined);
    if (opts.viewport !== undefined) {
      const v = normalizeViewport(opts.viewport, page.viewport);
      if (JSON.stringify(v) !== JSON.stringify(page.viewport)) await page.setViewport(v);
    }
    const url = opts.url ? normalizeUrl(opts.url, page.url) : page.url === 'about:blank' ? this.services.primaryUrl(project) : undefined;
    await this.streams.startBrowser(page, opts.quality ?? this.streams.current().quality, !!opts.restart, () => this.services.primaryUrl(project));
    if (url) await this.navigate(page, url);
    return page.state();
  }

  private async navigate(page: BrowserPage, url: string): Promise<void> {
    if (!urlAllowed(url, !!this.cfg.browserAnyUrl)) throw new RpcError('URL_NOT_ALLOWED', 'The preview only opens localhost URLs (set browserAnyUrl in ~/.rift/config.json to allow others)');
    await page.navigate(url);
  }

  private pageOf(p: any): BrowserPage {
    const page = this.browser.get(this.project(p));
    if (!page) throw new RpcError('NO_PAGE', 'Open the preview first');
    return page;
  }

  // ---------------------------------------------------------------------------------------------
  // RPC methods

  private buildHandlers(): Record<string, Handler> {
    return {
      'status.get': async () => ({
        agentVersion: AGENT_VERSION,
        account: this.account,
        claude: this.claudeStatus(),
        quota: this.quota.get(),
        tailscale: await tailscaleInfo(),
        settings: this.publicSettings(),
      }),
      // File icons from the user's VS Code icon theme, so the phone chat shows the same ones.
      'fileIcons.get': (p) => this.fileIcons.get(p.names, p.haveFonts),
      'app.visibility': (p, conn) => {
        conn.foreground = !!p.foreground;
        if (this.phoneLooking()) this.actions.controlState.touch();
        return { ok: true };
      },

      /** Battery, network, CPU and temperature for the phone's home screen (sampled while polled). */
      'system.stats': () => this.stats.get(),

      // terminals: output goes only to connections that opened or attached them
      'term.list': () => this.terminals.list(),
      'term.open': (p, conn) => this.terminals.open(p, conn.id, this.termSink(conn)),
      'term.attach': (p, conn) => this.terminals.attach(String(p.id), conn.id, this.termSink(conn), { cols: p.cols, rows: p.rows }),
      'term.input': (p) => {
        this.terminals.input(String(p.id), p.data);
        return { ok: true };
      },
      'term.resize': (p) => {
        this.terminals.resize(String(p.id), p);
        return { ok: true };
      },
      'term.close': (p) => {
        this.terminals.close(String(p.id));
        return { ok: true };
      },

      // actions: computer controls and the user's own scripts
      'actions.list': () => this.actions.list(),
      'actions.save': (p, conn) => {
        // Linking a file happens on the computer (Rift Desktop has no connection here): a phone only keeps or drops one.
        if (conn && p.file && p.file !== this.actions.all().find((a) => a.id === p.id)?.file) throw new RpcError('NOT_ALLOWED', 'Pick the script file in Rift Desktop');
        return this.actions.save(p);
      },
      'actions.file': (p, conn) => (!conn && typeof p.path === 'string' ? readScriptFile(normalizeScriptPath(p.path)) : this.actions.source(p.id)),
      'actions.delete': async (p) => {
        await this.actions.delete(p.id);
        return { ok: true };
      },
      'actions.reorder': (p) => {
        this.actions.reorder(p.ids, p.pinned);
        return { ok: true };
      },
      'actions.run': (p) => this.actions.run(p.id, { confirmed: p.confirmed === true, ...(typeof p.on === 'boolean' ? { on: p.on } : {}) }),
      'actions.stop': (p) => this.actions.stop(p.id, p.close === true),
      'actions.input': (p) => {
        this.actions.input(p.id, p.text);
        return { ok: true };
      },
      'actions.log': (p) => this.actions.output(p.id),
      'actions.apps': () => listApps(),
      'actions.shortcuts': () => listShortcuts(),
      'actions.widgetToken': (_p, conn) => ({ token: this.auth.issueWidgetToken(conn.deviceId!) }),

      // projects
      'projects.list': () => this.projects.list(),
      'projects.browse': (p) => this.projects.browse(p.path),
      'projects.open': async (p) => {
        const info = this.projects.open(String(p.path));
        await this.watch(info.path);
        const isRepo = await git.isRepo(info.path);
        return {
          project: info,
          isRepo,
          app: this.runner.get(info.path) ?? null,
          services: this.services.list(info.path),
          browser: this.browser.get(info.path)?.state() ?? null,
        };
      },
      'projects.createFlutter': (p) => this.projects.createFlutter(String(p.root), String(p.name)),
      'projects.clone': (p) => this.projects.clone(String(p.root), String(p.url), p.name ? String(p.name) : undefined),

      // the computer's files (home folder on macOS/Linux, every drive on Windows; reads also take temporary files)
      'host.browse': (p) => browseHost(p.path ? String(p.path) : undefined, !!p.hidden, p.folders ? (d) => this.projects.kindOf(d) : undefined),
      'host.read': (p) => readHostFile(String(p.path ?? '')),
      'host.raw': (p) => readRaw(assertReadablePath(p.path)),
      'host.chunk': (p) => readChunk(assertReadablePath(p.path), p.offset, p.length),
      'host.mkdir': (p) => ({ path: makeFolder(assertHostPath(p.path), p.name) }),
      /** Opens a browsed folder as a project, adding it to the allowed folders if needed. */
      'host.openFolder': (p) => ({ path: this.projects.allow(p.path) }),

      // files
      'fs.list': (p) => git.listDir(this.project(p), p.path ? String(p.path) : ''),
      'fs.mkdir': (p) => {
        const project = this.project(p);
        const rel = p.path ? git.safeRel(project, String(p.path)) : '';
        // A link inside the project may lead out of it.
        const parent = this.projects.assertAllowed(join(project, rel));
        if (!isWithin(project, parent)) throw new RpcError('FORBIDDEN', 'Path escapes the project');
        const made = basename(makeFolder(parent, p.name));
        return { path: rel ? `${rel}/${made}` : made };
      },
      'fs.read': (p) => git.readText(this.project(p), String(p.path)),
      'fs.raw': (p) => {
        const rel = git.safeRel(this.project(p), String(p.path));
        return readRaw(join(this.project(p), rel), rel);
      },
      'fs.chunk': (p) => {
        const rel = git.safeRel(this.project(p), String(p.path));
        return readChunk(join(this.project(p), rel), p.offset, p.length, rel);
      },
      /** @-mention search: files and folders ranked by name match. */
      'fs.search': async (p) => git.searchFiles(this.project(p), String(p.query ?? ''), Math.min(Number(p.limit ?? 30), 100)),

      // sessions
      'session.list': (p) => this.sessions.list(this.sessionDir(p)),
      /** Every session loaded on the computer, across projects and free chats (for the Active list). */
      'session.active': () => this.sessions.liveSessions().filter((s) => s.state !== 'closed').map((s) => s.summary()),
      'session.start': async (p, conn) => {
        const project = this.sessionDir(p);
        const s = this.sessions.start(project, p.resumeSdkId ? String(p.resumeSdkId) : undefined);
        this.focus(project, s.id, conn);
        const page = await this.transcriptPage(s.id, p);
        return { ...s.summary(), ...page };
      },
      /** Opens the project's last session (or a new one) — used when entering a workspace. */
      'session.resumeLast': async (p) => {
        const project = this.sessionDir(p);
        const last = this.projects.lastSession(project);
        let s;
        try {
          s = last ? this.sessions.ensure(last) : undefined;
        } catch {
          s = undefined;
        }
        s ??= this.sessions.start(project);
        this.projects.setLastSession(project, s.id);
        const page = await this.transcriptPage(s.id, p);
        return { ...s.summary(), ...page, pending: this.pendingOf(s.id) };
      },
      'session.open': async (p, conn) => {
        const s = this.sessions.ensure(String(p.id));
        this.focus(s.project, s.id, conn);
        const page = await this.transcriptPage(s.id, p);
        return { ...s.summary(), ...page, pending: this.pendingOf(s.id) };
      },
      'session.send': async (p) => {
        if (!claudeAvailable()) throw new RpcError('NO_CLAUDE', "Claude Code isn't installed on this computer. Install it and sign in to chat; devices and previews work without it.");
        const s = this.sessions.ensure(String(p.id));
        const upload = (i: any) => ({ name: i?.name == null ? undefined : String(i.name), mediaType: String(i?.mediaType ?? ''), data: String(i?.data ?? '') });
        const images = Array.isArray(p.images) ? p.images.map(upload) : [];
        const uploads = Array.isArray(p.uploads) ? p.uploads.map(upload) : [];
        const files = Array.isArray(p.files)
          ? p.files.map((f: any) => ({
              path: String(f?.path ?? f),
              startLine: Number.isInteger(f?.startLine) ? f.startLine : undefined,
              endLine: Number.isInteger(f?.endLine) ? f.endLine : undefined,
            }))
          : [];
        await s.send(String(p.text ?? ''), images, files, uploads);
        return { ok: true };
      },
      /** Bytes of an image or file sent with a prompt (`attachments[].ref` on user messages). */
      'session.attachment': async (p) => {
        const a = await this.sessions.attachment(String(p.id), String(p.ref));
        return { ...attachmentRef(a), data: a.data };
      },
      'session.interrupt': async (p) => {
        await this.sessions.get(String(p.id)).interrupt();
        return { ok: true };
      },
      /** Composer pickers: change model / effort / permission mode of a running session. */
      'session.configure': (p) =>
        this.sessions.ensure(String(p.id)).configure({ model: p.model, effort: p.effort, permissionMode: p.permissionMode }),
      'session.models': (p) => this.sessions.ensure(String(p.id)).models(),
      'session.commands': (p) => this.sessions.ensure(String(p.id)).commands(),
      'session.transcript': (p) => this.sessions.transcript(String(p.id), undefined, Number.isInteger(p.before) ? p.before : undefined),
      'session.history': (p) => this.bus.history(String(p.id), p.beforeSeq ?? undefined, Math.min(Number(p.limit ?? 200), 500)),
      'session.close': (p) => {
        this.sessions.get(String(p.id)).close('user');
        return { ok: true };
      },
      'permission.respond': (p) => {
        this.sessions.get(String(p.sessionId)).respondPermission(String(p.id), p.decision, p.message, p.mode == null ? undefined : String(p.mode));
        return { ok: true };
      },
      'question.answer': (p) => {
        this.sessions.get(String(p.sessionId)).answerQuestion(String(p.id), p.answers ?? {});
        return { ok: true };
      },
      'question.decline': (p) => {
        this.sessions.get(String(p.sessionId)).declineQuestion(String(p.id));
        return { ok: true };
      },

      // changes
      'changes.get': async (p) => {
        const project = this.project(p);
        await this.watch(project); // before reading, so nothing slips in between
        if (!(await git.isRepo(project))) return { isRepo: false, files: [] };
        const [files, branch] = await Promise.all([git.status(project), git.currentBranch(project)]);
        return { isRepo: true, files, branch };
      },
      'changes.between': (p) => git.changesBetween(this.project(p), String(p.from), String(p.to)),
      /** Commit history of every branch with a lane layout for the tree view. */
      'changes.log': async (p) => {
        const project = this.project(p);
        if (!(await git.isRepo(project))) return { isRepo: false, commits: [], hasMore: false };
        return { isRepo: true, ...(await git.log(project, Number(p.limit ?? 200))) };
      },
      /** One commit's files, plus the `from`/`to` ids `changes.diff` takes. */
      'changes.show': (p) => git.commitFiles(this.project(p), String(p.sha)),
      'changes.diff': (p) => git.fileDiff(this.project(p), String(p.file), p.from, p.to),
      'changes.discard': async (p) => {
        const project = this.project(p);
        const undo = await git.snapshot(project);
        await git.discard(project, String(p.file));
        return { undo };
      },
      'changes.undoDiscard': async (p) => {
        await git.restoreFrom(this.project(p), String(p.tree), String(p.file));
        return { ok: true };
      },
      'changes.commit': async (p) => ({ commit: await git.commit(this.project(p), String(p.message ?? ''), p.files) }),
      'changes.push': async (p) => ({ output: await git.push(this.project(p), p.force === true) }),

      // git graph: branches, tags and history operations
      'git.state': (p) => gitOps.state(this.project(p)),
      'git.branches': (p) => gitOps.branches(this.project(p)),
      'git.checkout': (p) => gitOps.checkout(this.project(p), String(p.ref ?? ''), p.kind === 'remote' || p.kind === 'commit' ? p.kind : 'branch'),
      'git.branchCreate': async (p) => {
        await gitOps.createBranch(this.project(p), String(p.name ?? ''), String(p.at ?? ''), p.checkout === true);
        return { ok: true };
      },
      'git.branchRename': async (p) => {
        await gitOps.renameBranch(this.project(p), String(p.from ?? ''), String(p.to ?? ''));
        return { ok: true };
      },
      'git.branchDelete': async (p) => {
        await gitOps.deleteBranch(this.project(p), String(p.name ?? ''), p.force === true);
        return { ok: true };
      },
      'git.tagCreate': async (p) => {
        await gitOps.createTag(this.project(p), String(p.name ?? ''), String(p.at ?? ''), typeof p.message === 'string' ? p.message : undefined);
        return { ok: true };
      },
      'git.tagDelete': async (p) => {
        await gitOps.deleteTag(this.project(p), String(p.name ?? ''));
        return { ok: true };
      },
      'git.merge': (p) => gitOps.merge(this.project(p), String(p.ref ?? '')),
      'git.rebase': (p) => gitOps.rebase(this.project(p), String(p.onto ?? '')),
      'git.cherryPick': (p) => gitOps.cherryPick(this.project(p), String(p.sha ?? '')),
      'git.revert': (p) => gitOps.revert(this.project(p), String(p.sha ?? '')),
      'git.reset': (p) => gitOps.reset(this.project(p), String(p.sha ?? ''), p.mode),
      'git.reword': (p) => gitOps.reword(this.project(p), String(p.sha ?? ''), String(p.message ?? ''), p.force === true),
      'git.continue': (p) => gitOps.continueOp(this.project(p)),
      'git.abort': async (p) => {
        await gitOps.abortOp(this.project(p));
        return { ok: true };
      },
      'git.fetch': async (p) => ({ output: await gitOps.fetch(this.project(p)) }),
      'git.pull': (p) => gitOps.pull(this.project(p)),
      'git.stash': async (p) => {
        await gitOps.stash(this.project(p), typeof p.message === 'string' ? p.message : undefined);
        return { ok: true };
      },
      'git.stashApply': (p) => gitOps.stashApply(this.project(p), Number(p.index), p.pop === true),
      'git.stashDrop': async (p) => {
        await gitOps.stashDrop(this.project(p), Number(p.index));
        return { ok: true };
      },
      'changes.init': async (p) => {
        await git.init(this.project(p));
        return { ok: true };
      },

      // devices & app
      'devices.list': (p) => this.devices.list({ all: p.all === true }),
      'devices.boot': async (p) => {
        const d = await this.devices.boot(String(p.id), { headless: p.headless !== false });
        return d;
      },
      'devices.shutdown': async (p) => {
        const d = await this.devices.find(String(p.id));
        if (this.streams.current().device?.id === d.id) await this.streams.stop();
        await this.devices.shutdown(d.id);
        return { ok: true };
      },
      'app.run': async (p) => {
        const project = this.project(p);
        const device = await this.devices.find(String(p.deviceId));
        return this.runner.run(project, device, { release: !!p.release, config: typeof p.config === 'string' ? p.config : undefined });
      },
      'app.configs': (p) => this.runner.configs(this.project(p), p.platform === 'ios' || p.platform === 'android' ? p.platform : undefined),
      'app.reload': (p) => this.runner.reload(this.project(p), !!p.full),
      'app.stop': async (p) => {
        await this.runner.stop(this.project(p));
        return { ok: true };
      },
      'app.get': (p) => this.runner.get(this.project(p)) ?? null,

      // services (dev servers and backends)
      'services.list': (p) => this.services.list(this.project(p)),
      'services.start': (p) => this.services.start(this.project(p), String(p.name ?? '')),
      'services.stop': async (p) => {
        await this.services.stop(this.project(p), String(p.name ?? ''));
        return this.services.get(this.project(p), String(p.name ?? '')) ?? null;
      },
      'services.restart': (p) => this.services.restart(this.project(p), String(p.name ?? '')),
      'services.logs': (p) => this.services.logs(this.project(p), String(p.name ?? ''), Number(p.limit ?? 500)),

      // web preview (Rift's headless Chrome)
      'browser.open': (p) =>
        this.openBrowser(this.project(p), {
          url: typeof p.url === 'string' && p.url ? p.url : undefined,
          viewport: p.viewport,
          quality: p.quality as Quality | undefined,
          restart: p.restart === true,
        }),
      'browser.get': (p) => this.browser.get(this.project(p))?.state() ?? null,
      'browser.viewport': async (p) => {
        const page = this.pageOf(p);
        await page.setViewport(normalizeViewport(p.viewport ?? p, page.viewport));
        return page.state();
      },
      'browser.navigate': async (p) => {
        const page = this.pageOf(p);
        await this.navigate(page, normalizeUrl(String(p.url ?? ''), page.url));
        return page.state();
      },
      'browser.back': async (p) => {
        const page = this.pageOf(p);
        await page.back();
        return page.state();
      },
      'browser.reload': async (p) => {
        const page = this.pageOf(p);
        await page.reload();
        return page.state();
      },
      'browser.console': (p) => this.pageOf(p).console(p.clear === true),
      'browser.close': async (p) => {
        const project = this.project(p);
        if (this.streams.currentPage()?.project === project) await this.streams.stop();
        await this.browser.close(project);
        return { ok: true };
      },

      // stream
      'stream.start': async (p) => {
        const d = await this.devices.find(String(p.deviceId));
        await this.streams.start(d, (p.quality ?? 'balanced') as Quality, p.restart === true);
        return this.streams.current();
      },
      'stream.stop': async () => {
        await this.streams.stop();
        return { ok: true };
      },
      'stream.get': () => this.streams.current(),
      /** Starts WebRTC for this connection; the offer/candidates arrive as `webrtc.signal` notifications. */
      'stream.connect': async (_p, conn) => {
        const peerId = await this.streams.connectPeer(conn.id, (msg) => this.send(conn, { jsonrpc: '2.0', method: 'webrtc.signal', params: msg }));
        return { peerId };
      },
      'stream.answer': (p, conn) => {
        this.streams.answer(conn.id, String(p.sdp), p.peerId ? String(p.peerId) : undefined);
        return { ok: true };
      },
      'stream.ice': (p, conn) => {
        this.streams.ice(conn.id, String(p.candidate ?? ''), String(p.mid ?? ''), p.peerId ? String(p.peerId) : undefined);
        return { ok: true };
      },
      'stream.disconnect': (_p, conn) => {
        this.streams.disconnectPeer(conn.id);
        return { ok: true };
      },
      'stream.input': (p, conn) => {
        this.streams.input(p.event as InputEvent, conn.id);
        return { ok: true };
      },

      // quota & settings
      'quota.get': () => this.quota.get(),
      'usage.get': (p) => this.usage.get(!!p.force),
      'settings.get': () => this.publicSettings(),
      'settings.set': (p) => {
        if (PERMISSION_MODES.includes(p.permissionMode)) this.cfg.permissionMode = p.permissionMode;
        if (typeof p.autoHotReload === 'boolean') this.cfg.autoHotReload = p.autoHotReload;
        if (typeof p.notifications === 'boolean') this.cfg.notifications = p.notifications;
        if (typeof p.subagents === 'boolean') this.cfg.subagents = p.subagents;
        if (PREVIEW_MODES.includes(p.previewMode)) this.cfg.previewMode = p.previewMode;
        if (Number.isInteger(p.maxTurns) && p.maxTurns >= 10 && p.maxTurns <= MAX_TURNS_LIMIT) {
          this.cfg.maxTurns = p.maxTurns;
          this.cfg.maxTurnsChosen = true;
        }
        saveConfig(this.cfg);
        const s = this.publicSettings();
        // Keeps every screen's toggles (e.g. the mute bell in VS Code and the app) in sync.
        this.bus.publish('settings.changed', s);
        return s;
      },
      'devices.paired': () => this.auth.list(),
      'devices.revoke': (p) => ({ revoked: this.auth.revoke(String(p.id)) }),
    };
  }

  /** The project's current session changed on one screen: remember it and tell the other screens. */
  private focus(project: string, sessionId: string, conn: Conn): void {
    if (this.projects.lastSession(project) === sessionId) return;
    this.projects.setLastSession(project, sessionId);
    this.bus.publish('session.focus', { sessionId, by: conn.client }, { project });
  }

  /**
   * The newest `transcript` items, for clients that ask for them while opening a chat: one round
   * trip instead of two, and the chat shows before its older part is sent. Read before the reply's
   * state and pending prompts, so those are the latest.
   */
  private async transcriptPage(id: string, p: any): Promise<{ transcript?: TranscriptPage }> {
    if (!Number.isInteger(p.transcript) || p.transcript <= 0) return {};
    return { transcript: await this.sessions.transcriptTail(id, Math.min(p.transcript, 600)) };
  }

  private pendingOf(sessionId: string) {
    // Pending requests are republished so a reconnecting phone can show them again.
    const s = this.sessions.liveSessions().find((x) => x.id === sessionId);
    if (!s) return [];
    return this.bus
      .history(sessionId, undefined, 500)
      .filter((e) => (e.type === 'permission.request' || e.type === 'question.request') && s.pending.has((e.data as any).id))
      .map((e) => ({ type: e.type, ...(e.data as object) }));
  }

  private selfTesting = false;

  /**
   * Preview self-test for the desktop app: runs one target's video through WebRTC inside this
   * process (same tools, same environment as a real preview) and reports what came out.
   * `boot` starts the most recently used simulator/emulator when none is running.
   */
  private async previewCheck(p: { target?: string; deviceId?: string; boot?: boolean }): Promise<PreviewCheckResult> {
    const target = p.target === 'android' || p.target === 'ios' ? p.target : 'web';
    const empty: PreviewCheckResult = { ok: false, target, frames: 0, keyframes: 0, rtpPackets: 0, kb: 0 };
    if (this.selfTesting) return { ...empty, code: 'busy', error: 'A preview check is already running.' };
    this.selfTesting = true;
    try {
      if (target === 'web') {
        const page = await this.browser.page(SELF_TEST, { ...VIEWPORT_PRESETS.phone });
        try {
          await page.send('Page.navigate', { url: SELF_TEST_PAGE });
          return await loopback(new BrowserSource(page, () => undefined), 'web', { page, device: 'Rift test page' });
        } finally {
          await this.browser.close(SELF_TEST);
        }
      }
      if (target === 'ios' && process.platform !== 'darwin') return { ...empty, code: 'unsupported', error: 'iOS simulators need a Mac.' };
      const mine = (await this.devices.list({ all: true })).filter((d) => d.platform === target);
      let dev = p.deviceId ? mine.find((d) => d.id === p.deviceId || d.serial === p.deviceId || d.avd === p.deviceId) : mine.find((d) => d.state === 'booted');
      if (!mine.length) return { ...empty, code: 'no-device', error: target === 'ios' ? 'No iOS simulators. Add one in Xcode.' : 'No Android emulators. Create one in Android Studio (Device Manager).' };
      if (!dev || dev.state !== 'booted') {
        const pick = dev ?? mine[0];
        if (!p.boot) return { ...empty, device: pick.name, code: 'not-booted', error: `${pick.name} is not running. Start it to run the check.` };
        dev = await this.devices.boot(pick.id);
      }
      if (this.streams.current().device?.id === dev.id)
        return { ...empty, device: dev.name, code: 'busy', error: `${dev.name} is streaming to your phone right now. Close the preview there and run the check again.` };
      const src = target === 'ios' ? new IdbSource(dev.id) : new ScrcpySource(dev.serial ?? dev.id);
      return await loopback(src, target, { device: dev.name });
    } catch (e) {
      return { ...empty, code: 'failed', error: (e as Error).message };
    } finally {
      this.selfTesting = false;
    }
  }

  // ---------------------------------------------------------------------------------------------
  // local admin socket (CLI: pair, devices, quota). Unix socket, owner-only permissions.

  private async listenAdmin(): Promise<void> {
    const path = adminEndpoint();
    const pipe = path.startsWith('\\\\');
    if (!pipe && existsSync(path)) rmSync(path);
    this.admin = createServer(async (req, res) => {
      const body = await new Promise<string>((r) => {
        let b = '';
        req.on('data', (c) => (b += c));
        req.on('end', () => r(b));
      });
      const p = body ? JSON.parse(body) : {};
      const ok = (data: unknown) => {
        res.writeHead(200, { 'content-type': 'application/json' });
        res.end(JSON.stringify(data));
      };
      try {
        switch (req.url) {
          case '/pair-code':
            return ok({ code: this.auth.newPairCode() });
          case '/pair-link':
            return ok(await pairLink(this.cfg, this.auth.newPairCode()));
          case '/shutdown':
            // Used by the VS Code extension when it upgrades the agent. Same path as SIGTERM.
            ok({ ok: true });
            setTimeout(() => process.emit('SIGTERM'), 100);
            return;
          case '/roots/add': {
            // The VS Code extension allows the folders the user opened there (same local user).
            const added = addAllowedRoot(this.cfg, String(p.path ?? ''));
            if (added) saveConfig(this.cfg);
            return ok({ added, roots: this.cfg.allowedRoots });
          }
          case '/devices':
            return ok(this.auth.list());
          case '/running-devices':
            // Desktop's menu bar: simulators and emulators running now (`/devices` is the paired phones).
            return ok(await this.devices.running());
          case '/running-devices/shutdown':
            return ok(await this.handlers['devices.shutdown'](p, undefined as unknown as Conn));
          case '/revoke':
            return ok({ revoked: this.auth.revoke(String(p.id)) });
          case '/quota':
            return ok(this.quota.get());
          case '/usage':
            // Desktop Overview: plan usage (zero tokens; cached for a minute unless `force`).
            return ok(await this.usage.get(!!p.force));
          case '/quota/clear':
            this.quota.clear();
            return ok({ ok: true });
          case '/quota/simulate':
            // Test hook: feed a rate-limit event as if the SDK had emitted it.
            return ok({ stopped: this.quota.onRateLimit(p) });
          case '/connections':
            // Live clients (desktop app's "phone connected" check). `viaTailnet`: it came through `tailscale serve`.
            return ok(
              this.signedIn().map((c) => ({
                id: c.id,
                client: c.client,
                deviceId: c.deviceId,
                deviceName: c.deviceName,
                connectedAt: c.connectedAt,
                viaTailnet: !!c.login,
                rttMs: c.rttMs,
                foreground: c.foreground,
              })),
            );
          case '/streams': {
            // Video peers per connection, with the address pair in use (should be the Tailscale IP).
            const byConn = new Map([...this.conns.values()].map((c) => [c.id, c]));
            const cur = this.streams.current();
            return ok({
              source: { kind: cur.kind, device: cur.device?.name, project: cur.project, width: cur.width, height: cur.height },
              tailscaleIp: await tailscaleIp(),
              peers: this.streams.peerStats().map((p) => ({ ...p, deviceId: byConn.get(p.connId)?.deviceId, deviceName: byConn.get(p.connId)?.deviceName })),
            });
          }
          case '/settings':
            // Desktop app: read settings, or change them the same way the phone does (one source of truth).
            return ok(Object.keys(p).length ? await this.handlers['settings.set'](p, undefined as unknown as Conn) : this.publicSettings());
          case '/actions/list':
          case '/actions/save':
          case '/actions/delete':
          case '/actions/run':
          case '/actions/stop':
          case '/actions/input':
          case '/actions/log':
          case '/actions/file':
          case '/actions/apps':
          case '/actions/shortcuts':
            // Desktop's Actions page: the same handlers the phone uses.
            return ok(await this.handlers[req.url.slice(1).replace('/', '.')](p, undefined as unknown as Conn));
          case '/preview-check':
            return ok(await this.previewCheck(p));
          case '/status':
            return ok({
              agentVersion: AGENT_VERSION,
              account: this.account,
              quota: this.quota.get(),
              connections: this.signedIn().length,
              sessions: this.sessions.liveSessions().length,
              running: this.sessions.liveSessions().filter((s) => s.state === 'running' || s.state === 'starting' || s.state === 'waiting').length,
              startedAt: this.startedAt,
              port: this.cfg.port,
              pid: process.pid,
            });
          default:
            res.writeHead(404).end();
        }
      } catch (e) {
        res.writeHead(500).end(JSON.stringify({ error: (e as Error).message }));
      }
    });
    await new Promise<void>((r) => this.admin!.listen(path, r));
    if (!pipe) chmodSync(path, 0o600);
  }
}

/** The computer the agent runs on, so clients can say "your PC" or "your Mac". */
function hostInfo(paired = false): { os: NodeJS.Platform; name: string; home?: string } {
  // `home` (free chats run there) only goes to paired clients: it holds the account name.
  return { os: process.platform, name: osHostname().replace(/\.local$/, ''), ...(paired ? { home: homeDir() } : {}) };
}

/**
 * Features this agent supports; clients hide the rest. A client talking to an older agent (no
 * `capabilities` field) assumes everything.
 */
/** Set once node-pty has loaded (see the constructor). */
let terminalAvailable = false;

function capabilities(): string[] {
  const caps = ['android-emu', 'web-preview', 'services', 'attachments', 'launch-configs', 'system-stats', 'home-chat', 'actions'];
  if (terminalAvailable) caps.push('terminal');
  if (process.platform === 'darwin') caps.push('ios-sim');
  return caps;
}
