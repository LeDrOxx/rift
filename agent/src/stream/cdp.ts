import { EventEmitter } from 'node:events';
import type { Readable, Writable } from 'node:stream';

/** Splits the `--remote-debugging-pipe` byte stream into messages (each ends with a NUL byte). */
export class NulSplitter {
  private parts: Buffer[] = [];

  push(chunk: Buffer): string[] {
    const out: string[] = [];
    let start = 0;
    for (let i = chunk.indexOf(0); i >= 0; i = chunk.indexOf(0, start)) {
      this.parts.push(chunk.subarray(start, i));
      out.push(Buffer.concat(this.parts).toString('utf8'));
      this.parts = [];
      start = i + 1;
    }
    if (start < chunk.length) this.parts.push(Buffer.from(chunk.subarray(start)));
    return out;
  }
}

export class CdpError extends Error {}

/**
 * Chrome DevTools Protocol over Chrome's debugging pipe (fd 3 = commands to Chrome, fd 4 =
 * replies and events), so Chrome never opens a debugging port. Flattened sessions: page commands
 * carry the `sessionId` from `Target.attachToTarget {flatten: true}`.
 *
 * Emits 'event' (method, params, sessionId?) and 'close'.
 */
export class CdpConnection extends EventEmitter {
  private nextId = 1;
  private waiting = new Map<number, { resolve: (v: any) => void; reject: (e: Error) => void; timer: NodeJS.Timeout }>();
  private closed = false;

  constructor(private out: Writable, input: Readable) {
    super();
    const split = new NulSplitter();
    input.on('data', (chunk: Buffer) => {
      for (const raw of split.push(chunk)) this.onMessage(raw);
    });
    input.on('close', () => this.close());
    out.on('error', () => this.close());
  }

  send<T = any>(method: string, params: Record<string, unknown> = {}, sessionId?: string, timeoutMs = 30_000): Promise<T> {
    if (this.closed) return Promise.reject(new CdpError('Chrome is not running'));
    const id = this.nextId++;
    const msg: Record<string, unknown> = { id, method, params };
    if (sessionId) msg.sessionId = sessionId;
    return new Promise<T>((resolve, reject) => {
      const timer = setTimeout(() => {
        this.waiting.delete(id);
        reject(new CdpError(`${method} timed out`));
      }, timeoutMs);
      this.waiting.set(id, { resolve, reject, timer });
      this.out.write(JSON.stringify(msg) + '\0');
    });
  }

  private onMessage(raw: string): void {
    let m: any;
    try {
      m = JSON.parse(raw);
    } catch {
      return;
    }
    if (typeof m.id === 'number') {
      const w = this.waiting.get(m.id);
      if (!w) return;
      this.waiting.delete(m.id);
      clearTimeout(w.timer);
      if (m.error) w.reject(new CdpError(m.error.message ?? 'CDP error'));
      else w.resolve(m.result ?? {});
      return;
    }
    if (typeof m.method === 'string') this.emit('event', m.method, m.params ?? {}, m.sessionId);
  }

  close(): void {
    if (this.closed) return;
    this.closed = true;
    for (const w of this.waiting.values()) {
      clearTimeout(w.timer);
      w.reject(new CdpError('Chrome closed'));
    }
    this.waiting.clear();
    this.emit('close');
  }

  get isClosed(): boolean {
    return this.closed;
  }
}
