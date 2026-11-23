import { accessSync, chmodSync, constants, existsSync } from 'node:fs';
import { createRequire } from 'node:module';
import { basename, dirname, join } from 'node:path';
import { randomUUID } from 'node:crypto';
import type { IPty } from 'node-pty';
import { homeDir } from './paths.js';
import { IS_WIN } from './proc.js';
import { RpcError } from './rpcError.js';

/** Most shells open at once; each keeps running while no client is attached. */
export const MAX_TERMINALS = 6;
/** Output kept per shell so a reattaching client can redraw its screen. */
export const SCROLLBACK_BYTES = 256 * 1024;
/** Output is sent at most this often (ms), batched, instead of once per write. */
const FLUSH_MS = 16;

type PtyModule = typeof import('node-pty');
let pty: PtyModule | null | undefined;

/**
 * Loads node-pty once. Its macOS `spawn-helper` must be executable, but installs that skip
 * install scripts (packaging, npm's script approval) leave it 0644: fix that before first use.
 * Returns null when the native module isn't there for this platform (the capability is dropped).
 */
export async function loadPty(): Promise<PtyModule | null> {
  if (pty !== undefined) return pty;
  try {
    const require = createRequire(import.meta.url);
    const root = dirname(require.resolve('node-pty/package.json'));
    if (!IS_WIN) {
      for (const dir of ['build/Release', `prebuilds/${process.platform}-${process.arch}`]) {
        const helper = join(root, dir, 'spawn-helper');
        if (!existsSync(helper)) continue;
        try {
          accessSync(helper, constants.X_OK);
        } catch {
          chmodSync(helper, 0o755);
        }
      }
    }
    const m: any = await import('node-pty');
    pty = (m.default ?? m) as PtyModule;
  } catch (e) {
    console.error(`[terminal] node-pty unavailable: ${(e as Error).message}`);
    pty = null;
  }
  return pty;
}

/** Keeps the last `max` characters of a stream (UTF-16 units; close enough to bytes for a limit). */
export class Ring {
  private parts: string[] = [];
  private size = 0;
  constructor(private max: number) {}
  push(s: string): void {
    this.parts.push(s);
    this.size += s.length;
    // Drop whole old chunks, then trim the oldest remaining one to fit exactly.
    while (this.size - this.parts[0].length >= this.max) this.size -= this.parts.shift()!.length;
    if (this.size > this.max) {
      const cut = this.size - this.max;
      this.parts[0] = this.parts[0].slice(cut);
      this.size -= cut;
    }
  }
  text(): string {
    return this.parts.join('');
  }
}

/** The user's login shell and its arguments, as an argv (never a command string). */
export function defaultShell(env: NodeJS.ProcessEnv = process.env, platform: NodeJS.Platform = process.platform, exists = existsSync): { file: string; args: string[] } {
  if (platform === 'win32') {
    const root = env.SystemRoot ?? 'C:\\Windows';
    const pf = env.ProgramFiles ?? 'C:\\Program Files';
    const pwsh = join(pf, 'PowerShell', '7', 'pwsh.exe');
    if (exists(pwsh)) return { file: pwsh, args: ['-NoLogo'] };
    return { file: join(root, 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe'), args: ['-NoLogo'] };
  }
  const fallback = platform === 'darwin' ? '/bin/zsh' : '/bin/bash';
  const sh = env.SHELL && exists(env.SHELL) ? env.SHELL : fallback;
  return { file: sh, args: ['-l'] };
}

/** The shell's environment: the agent's own minus Anthropic credentials, with a colour terminal. */
export function shellEnv(env: NodeJS.ProcessEnv = process.env): Record<string, string> {
  const out: Record<string, string> = {};
  for (const [k, v] of Object.entries(env)) {
    if (v === undefined || k.startsWith('ANTHROPIC_')) continue;
    out[k] = v;
  }
  out.TERM = 'xterm-256color';
  out.COLORTERM = 'truecolor';
  return out;
}

export interface TerminalInfo {
  id: string;
  title: string;
  cwd: string;
  startedAt: number;
  exited?: number;
}

export type TerminalSink = (msg: { method: 'term.data'; params: { id: string; data: string } } | { method: 'term.exit'; params: { id: string; code: number } }) => void;

class Terminal {
  readonly id = randomUUID();
  readonly startedAt = Date.now();
  readonly ring = new Ring(SCROLLBACK_BYTES);
  exitCode?: number;
  /** Connection id → where its output goes. */
  readonly sinks = new Map<string, TerminalSink>();
  private pending = '';
  private timer?: NodeJS.Timeout;

  constructor(readonly proc: IPty, readonly cwd: string, readonly title: string) {
    proc.onData((d) => {
      this.ring.push(d);
      this.pending += d;
      this.timer ??= setTimeout(() => this.flush(), FLUSH_MS);
    });
    proc.onExit(({ exitCode }) => {
      this.flush();
      this.exitCode = exitCode;
      for (const send of this.sinks.values()) send({ method: 'term.exit', params: { id: this.id, code: exitCode } });
    });
  }

  private flush(): void {
    clearTimeout(this.timer);
    this.timer = undefined;
    if (!this.pending) return;
    const data = this.pending;
    this.pending = '';
    for (const send of this.sinks.values()) send({ method: 'term.data', params: { id: this.id, data } });
  }

  info(): TerminalInfo {
    return { id: this.id, title: this.title, cwd: this.cwd, startedAt: this.startedAt, exited: this.exitCode };
  }
}

const clampSize = (v: unknown, def: number, max: number) => (Number.isInteger(v) && (v as number) > 0 ? Math.min(v as number, max) : def);

/**
 * Shells on the computer for the phone's Terminal screen. They outlive the connection that opened
 * them (a phone goes to the background all the time) until closed or the agent stops.
 */
export class Terminals {
  private terms = new Map<string, Terminal>();

  constructor(private resolveCwd: (cwd: string) => string) {}

  list(): TerminalInfo[] {
    return [...this.terms.values()].map((t) => t.info());
  }

  async open(p: { cols?: unknown; rows?: unknown; cwd?: unknown }, connId: string, sink: TerminalSink): Promise<TerminalInfo> {
    const mod = await loadPty();
    if (!mod) throw new RpcError('NO_TERMINAL', "Terminals aren't available on this computer");
    for (const [id, t] of this.terms) if (t.exitCode !== undefined) this.terms.delete(id);
    if (this.terms.size >= MAX_TERMINALS) throw new RpcError('TOO_MANY', `At most ${MAX_TERMINALS} terminals; close one first`);
    const cwd = typeof p.cwd === 'string' && p.cwd ? this.resolveCwd(p.cwd) : homeDir();
    const { file, args } = defaultShell();
    const proc = mod.spawn(file, args, {
      name: 'xterm-256color',
      cols: clampSize(p.cols, 80, 500),
      rows: clampSize(p.rows, 24, 300),
      cwd,
      env: shellEnv(),
    });
    const t = new Terminal(proc, cwd, basename(file).replace(/\.exe$/i, ''));
    t.sinks.set(connId, sink);
    this.terms.set(t.id, t);
    return t.info();
  }

  /** Starts sending a shell's output to this connection; returns the scrollback to redraw from. */
  attach(id: string, connId: string, sink: TerminalSink, size?: { cols?: unknown; rows?: unknown }): { buffer: string; exited?: number } {
    const t = this.get(id);
    t.sinks.set(connId, sink);
    if (size && t.exitCode === undefined) this.resize(id, size);
    return { buffer: t.ring.text(), exited: t.exitCode };
  }

  input(id: string, data: unknown): void {
    const t = this.get(id);
    if (typeof data !== 'string') throw new RpcError('BAD_INPUT', 'Input must be text');
    if (t.exitCode === undefined) t.proc.write(data);
  }

  resize(id: string, p: { cols?: unknown; rows?: unknown }): void {
    const t = this.get(id);
    if (t.exitCode === undefined) t.proc.resize(clampSize(p.cols, 80, 500), clampSize(p.rows, 24, 300));
  }

  close(id: string): void {
    const t = this.get(id);
    t.sinks.clear();
    this.terms.delete(id);
    if (t.exitCode === undefined) {
      try {
        t.proc.kill();
      } catch {
        /* already gone */
      }
    }
  }

  /** A connection went away: stop sending to it (its shells keep running). */
  detach(connId: string): void {
    for (const t of this.terms.values()) t.sinks.delete(connId);
  }

  closeAll(): void {
    for (const id of [...this.terms.keys()]) this.close(id);
  }

  private get(id: unknown): Terminal {
    const t = this.terms.get(String(id));
    if (!t) throw new RpcError('NOT_FOUND', 'No such terminal');
    return t;
  }
}
