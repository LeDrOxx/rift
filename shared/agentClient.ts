/**
 * The local agent's WebSocket client, shared by the VS Code extension and Rift Desktop's chat
 * window (esbuild bundles it into both; the JetBrains plugin has its own in Kotlin).
 */
import { EventEmitter } from 'node:events';
import { adminEndpoint, adminRequest, agentPort, NOT_RUNNING, RIFT_DIR } from './agentLocal';

export { adminEndpoint, adminRequest, agentPort, NOT_RUNNING, RIFT_DIR };

export const PROTOCOL_VERSION = 1;

export class RpcError extends Error {
  constructor(public code: string, message: string, public data?: unknown) {
    super(message);
  }
}

export type ConnState = 'connecting' | 'connected' | 'offline';

/** The WHATWG WebSocket surface we use: Node/Electron's global WebSocket and the `ws` package both have it. */
export interface SocketLike {
  readonly readyState: number;
  onopen: ((ev: any) => void) | null;
  onmessage: ((ev: { data: unknown }) => void) | null;
  onclose: ((ev: any) => void) | null;
  onerror: ((ev: any) => void) | null;
  send(data: string): void;
  close(): void;
}
export type SocketFactory = new (url: string) => SocketLike;

export interface ClientOptions {
  /** `hello.client`: `vscode` or `desktop`. */
  kind: 'vscode' | 'desktop';
  /** Shown in the agent's paired-devices list ("VS Code (mac)"). */
  deviceName: string;
  WebSocket: SocketFactory;
}

const OPEN = 1;

export interface TokenStore {
  get(): Promise<string | undefined>;
  set(token: string): Promise<void>;
  clear(): Promise<void>;
}

async function localPairCode(): Promise<string> {
  return (await adminRequest<{ code: string }>('/pair-code')).code;
}

/**
 * Connection to the local Rift agent (ws://127.0.0.1). Pairs itself automatically through the
 * admin socket, reconnects with backoff and replays missed events via lastSeq — the same
 * protocol the iPhone app uses, so both are live views of the same sessions.
 */
export class RiftClient extends EventEmitter {
  state: ConnState = 'connecting';
  lastError?: string;
  hello: any = {};
  private ws?: SocketLike;
  private nextId = 0;
  private calls = new Map<number, { resolve: (v: any) => void; reject: (e: Error) => void; timer: NodeJS.Timeout }>();
  private lastSeq = 0;
  private attempt = 0;
  private retry?: NodeJS.Timeout;
  private disposed = false;

  constructor(private tokens: TokenStore, private opts: ClientOptions) {
    super();
  }

  start(): void {
    void this.connect();
  }

  private set(s: ConnState): void {
    this.state = s;
    this.emit('state', s);
  }

  private async connect(): Promise<void> {
    if (this.disposed) return;
    clearTimeout(this.retry);
    this.set('connecting');
    try {
      await this.open();
      let token = await this.tokens.get();
      if (!token) token = await this.pair();
      try {
        this.hello = await this.call('hello', { protocolVersion: PROTOCOL_VERSION, token, lastSeq: this.lastSeq || undefined, client: this.opts.kind });
      } catch (e) {
        if (e instanceof RpcError && e.code === 'BAD_TOKEN') {
          await this.tokens.clear();
          token = await this.pair();
          this.hello = await this.call('hello', { protocolVersion: PROTOCOL_VERSION, token, client: this.opts.kind });
        } else throw e;
      }
      if (!this.lastSeq) this.lastSeq = this.hello.lastSeq ?? 0;
      this.attempt = 0;
      this.lastError = undefined;
      this.set('connected');
    } catch (e) {
      this.lastError = (e as Error).message;
      this.drop();
      this.scheduleRetry();
    }
  }

  private open(): Promise<void> {
    return new Promise((resolve, reject) => {
      const ws = new this.opts.WebSocket(`ws://127.0.0.1:${agentPort()}/ws`);
      let settled = false;
      const t = setTimeout(() => {
        settled = true;
        ws.close();
        reject(new Error('Timed out connecting to the Rift agent'));
      }, 8000);
      ws.onopen = () => {
        clearTimeout(t);
        if (settled) return;
        settled = true;
        this.ws = ws;
        resolve();
      };
      ws.onerror = (e: any) => {
        clearTimeout(t);
        if (settled) return;
        settled = true;
        reject(new Error(`${NOT_RUNNING} (${e?.message ?? e?.error?.message ?? 'connection refused'})`));
      };
      ws.onmessage = (ev) => this.onMessage(String(ev.data));
      ws.onclose = () => {
        if (this.ws !== ws) return;
        this.ws = undefined;
        for (const [, c] of this.calls) {
          clearTimeout(c.timer);
          c.reject(new RpcError('DISCONNECTED', 'Connection lost'));
        }
        this.calls.clear();
        if (!this.disposed) this.scheduleRetry();
      };
    });
  }

  /** Closes the current socket without its close handler scheduling another retry. */
  private drop(): void {
    const ws = this.ws;
    this.ws = undefined;
    try {
      ws?.close();
    } catch {
      /* already closed */
    }
  }

  private async pair(): Promise<string> {
    const code = await localPairCode();
    const r = await this.call('pair.claim', { code, deviceName: this.opts.deviceName });
    await this.tokens.set(r.token);
    return r.token;
  }

  private scheduleRetry(): void {
    if (this.disposed) return;
    this.set('offline');
    clearTimeout(this.retry);
    const secs = Math.min(30, 2 ** this.attempt++);
    this.retry = setTimeout(() => void this.connect(), secs * 1000);
  }

  reconnectNow(): void {
    this.attempt = 0;
    this.drop();
    void this.connect();
  }

  private onMessage(raw: string): void {
    let m: any;
    try {
      m = JSON.parse(raw);
    } catch {
      return;
    }
    if (m.id !== undefined && this.calls.has(m.id)) {
      const c = this.calls.get(m.id)!;
      this.calls.delete(m.id);
      clearTimeout(c.timer);
      if (m.error) c.reject(new RpcError(m.error.code, m.error.message, m.error.data));
      else c.resolve(m.result);
      return;
    }
    if (m.method === 'event') {
      const ev = m.params;
      if (ev.seq > this.lastSeq) this.lastSeq = ev.seq;
      this.emit('event', ev);
    } else if (typeof m.method === 'string') {
      this.emit('notification', m.method, m.params);
    }
  }

  call(method: string, params: Record<string, unknown> = {}, timeoutMs = 60_000): Promise<any> {
    const ws = this.ws;
    if (!ws || ws.readyState !== OPEN) return Promise.reject(new RpcError('OFFLINE', this.lastError ?? 'Not connected to the Rift agent'));
    const id = ++this.nextId;
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        this.calls.delete(id);
        reject(new RpcError('TIMEOUT', `${method} timed out`));
      }, timeoutMs);
      this.calls.set(id, { resolve, reject, timer });
      ws.send(JSON.stringify({ jsonrpc: '2.0', id, method, params }));
    });
  }

  dispose(): void {
    this.disposed = true;
    clearTimeout(this.retry);
    this.drop();
    this.removeAllListeners();
  }
}
