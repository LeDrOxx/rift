import { spawn, type ChildProcess } from 'node:child_process';
import { buildHelper, nativeFile } from './nativeHelper.js';
import { IS_MAC, IS_WIN, killTree, readLines } from './proc.js';

/** What the controls act on, as it is now. A field is missing when the computer can't tell. */
export interface ControlState {
  muted?: boolean;
  /** 0-100 */
  volume?: number;
  locked?: boolean;
  displayOff?: boolean;
}

/** One line from the helper (`rift-control watch`), or undefined for anything else. */
export function parseControlState(line: string): ControlState | undefined {
  let j: any;
  try {
    j = JSON.parse(line);
  } catch {
    return undefined;
  }
  if (!j || typeof j !== 'object' || Array.isArray(j)) return undefined;
  const out: ControlState = {};
  for (const k of ['muted', 'locked', 'displayOff'] as const) if (typeof j[k] === 'boolean') out[k] = j[k];
  if (Number.isInteger(j.volume) && j.volume >= 0 && j.volume <= 100) out.volume = j.volume;
  return out;
}

type WatchCommand = { file: string; args: string[] };

async function watchCommand(): Promise<WatchCommand | undefined> {
  if (IS_MAC) {
    const file = await buildHelper('rift-control');
    return file ? { file, args: ['watch'] } : undefined;
  }
  if (IS_WIN) {
    const file = `${process.env.SystemRoot ?? 'C:\\Windows'}\\System32\\WindowsPowerShell\\v1.0\\powershell.exe`;
    return { file, args: ['-NoLogo', '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', nativeFile('rift-control.ps1'), '-Action', 'watch', '-ParentId', String(process.pid)] };
  }
  return undefined;
}

const IDLE_MS = 15_000;
/** How long a first reading may hold up `actions.list`. */
const FIRST_MS = 1000;

/**
 * Follows the state of the controls through one long-running helper, which prints a line per change.
 * It only runs while someone is looking: `wanted()` says so, or `current()` was called lately.
 */
export class ControlWatch {
  private state: ControlState = {};
  private proc?: ChildProcess;
  private timer?: NodeJS.Timeout;
  private askedAt = 0;
  private first: Promise<void> = Promise.resolve();
  /** The helper ended without a single reading: don't start it over and over. */
  private broken = false;

  constructor(private o: { wanted: () => boolean; onChange: (s: ControlState) => void; command?: () => Promise<WatchCommand | undefined> }) {}

  /** The state now; starts following it if needed. Empty where that isn't possible. */
  async current(): Promise<ControlState> {
    this.touch();
    let t: NodeJS.Timeout | undefined;
    await Promise.race([this.first, new Promise((r) => (t = setTimeout(r, FIRST_MS)))]);
    clearTimeout(t);
    return { ...this.state };
  }

  touch(): void {
    this.askedAt = Date.now();
    if (this.timer || this.broken) return;
    this.timer = setInterval(() => {
      if (!this.o.wanted() && Date.now() - this.askedAt > IDLE_MS) this.stop();
      else if (!this.proc) this.start();
    }, 5000);
    this.timer.unref();
    this.start();
  }

  /** A control just reported its result: show it without waiting for the helper to notice. */
  learned(patch: ControlState): void {
    if (this.proc) this.set({ ...this.state, ...patch });
  }

  stop(): void {
    clearInterval(this.timer);
    this.timer = undefined;
    const proc = this.proc;
    this.proc = undefined;
    this.state = {};
    killTree(proc);
  }

  private set(next: ControlState, always = false): void {
    if (!always && JSON.stringify(parseControlState(JSON.stringify(next))) === JSON.stringify(this.state)) return;
    this.state = parseControlState(JSON.stringify(next)) ?? {};
    this.o.onChange({ ...this.state });
  }

  private start(): void {
    this.first = (async () => {
      const cmd = await (this.o.command ?? watchCommand)().catch(() => undefined);
      if (!cmd) this.broken = true;
      // Stopped, or started again, while the helper was looked up.
      if (!cmd || !this.timer || this.proc) return;
      const proc = spawn(cmd.file, cmd.args, { stdio: ['pipe', 'pipe', 'ignore'], windowsHide: true });
      this.proc = proc;
      let seen = false;
      await new Promise<void>((ready) => {
        readLines(proc.stdout!, (line) => {
          const s = parseControlState(line);
          if (!s || this.proc !== proc) return;
          // Clients may still hold what they saw before the last pause.
          this.set(s, !seen);
          seen = true;
          ready();
        });
        const gone = () => {
          ready();
          if (this.proc !== proc) return;
          this.proc = undefined;
          this.broken = !seen;
          this.set({});
        };
        proc.on('error', gone);
        proc.on('exit', gone);
        proc.stdin!.on('error', () => undefined);
      });
    })();
  }
}
