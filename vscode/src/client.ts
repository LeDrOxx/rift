import { EventEmitter } from 'node:events';
import { readFileSync, existsSync } from 'node:fs';
import { request } from 'node:http';
import { homedir, hostname } from 'node:os';
import { join } from 'node:path';
import WebSocket from 'ws';

export const PROTOCOL_VERSION = 1;
const RIFT_DIR = process.env.RIFT_HOME ?? join(homedir(), '.rift');

export class RpcError extends Error {
  constructor(public code: string, message: string, public data?: unknown) {
    super(message);
  }
}

export type ConnState = 'connecting' | 'connected' | 'offline';

export interface TokenStore {
  get(): Promise<string | undefined>;
  set(token: string): Promise<void>;
  clear(): Promise<void>;
}

function agentPort(): number {
  try {
    return JSON.parse(readFileSync(join(RIFT_DIR, 'config.json'), 'utf8')).port ?? 7878;
  } catch {
    return 7878;
  }
}

/** Asks the local agent for a one-time pairing code over its owner-only Unix socket. */
function localPairCode(): Promise<string> {
  const sock = join(RIFT_DIR, 'admin.sock');
  return new Promise((resolve, reject) => {
    if (!existsSync(sock)) return reject(new Error('The Rift agent is not running on this Mac (run scripts/setup.sh).'));
    const req = request({ socketPath: sock, path: '/pair-code', method: 'POST' }, (res) => {
      let b = '';
      res.on('data', (c) => (b += c));
      res.on('end', () => {
        try {
          resolve(JSON.parse(b).code);
        } catch (e) {
          reject(e);
        }
      });
    });
    req.on('error', reject);
    req.end('{}');
  });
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
  private ws?: WebSocket;
  private nextId = 0;
  private calls = new Map<number, { resolve: (v: any) => void; reject: (e: Error) => void; timer: NodeJS.Timeout }>();
  private lastSeq = 0;
  private attempt = 0;
  private retry?: NodeJS.Timeout;
  private disposed = false;

  constructor(private tokens: TokenStore) {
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
        this.hello = await this.call('hello', { protocolVersion: PROTOCOL_VERSION, token, lastSeq: this.lastSeq || undefined, client: 'vscode' });
      } catch (e) {
        if (e instanceof RpcError && e.code === 'BAD_TOKEN') {
          await this.tokens.clear();
          token = await this.pair();
          this.hello = await this.call('hello', { protocolVersion: PROTOCOL_VERSION, token, client: 'vscode' });
        } else throw e;
      }
      if (!this.lastSeq) this.lastSeq = this.hello.lastSeq ?? 0;
      this.attempt = 0;
      this.lastError = undefined;
      this.set('connected');
    } catch (e) {
      this.lastError = (e as Error).message;
      this.ws?.terminate();
      this.scheduleRetry();
    }
  }

  private open(): Promise<void> {
    return new Promise((resolve, reject) => {
      const ws = new WebSocket(`ws://127.0.0.1:${agentPort()}/ws`);
      const t = setTimeout(() => {
        ws.terminate();
        reject(new Error('Timed out connecting to the Rift agent'));
      }, 8000);
      ws.once('open', () => {
        clearTimeout(t);
        this.ws = ws;
        resolve();
      });
      ws.once('error', (e) => {
        clearTimeout(t);
        reject(new Error(`Can't reach the Rift agent on this Mac (${(e as Error).message}). Is it running? Try scripts/setup.sh.`));
      });
      ws.on('message', (raw) => this.onMessage(String(raw)));
      ws.on('close', () => {
        if (this.ws !== ws) return;
        this.ws = undefined;
        for (const [, c] of this.calls) {
          clearTimeout(c.timer);
          c.reject(new RpcError('DISCONNECTED', 'Connection lost'));
        }
        this.calls.clear();
        if (!this.disposed) this.scheduleRetry();
      });
    });
  }

  private async pair(): Promise<string> {
    const code = await localPairCode();
    const r = await this.call('pair.claim', { code, deviceName: `VS Code (${hostname().replace(/\.local$/, '')})` });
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
    this.ws?.terminate();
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
    }
  }

  call(method: string, params: Record<string, unknown> = {}, timeoutMs = 60_000): Promise<any> {
    const ws = this.ws;
    if (!ws || ws.readyState !== ws.OPEN) return Promise.reject(new RpcError('OFFLINE', this.lastError ?? 'Not connected to the Rift agent'));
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
    this.ws?.close();
    this.removeAllListeners();
  }
}
