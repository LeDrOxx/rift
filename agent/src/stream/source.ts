import { EventEmitter } from 'node:events';

export type Quality = 'low' | 'balanced' | 'sharp';

/** Input from the phone. Coordinates are normalised 0–1 in the video frame. */
export type InputEvent =
  | { type: 'touch'; action: 'down' | 'move' | 'up' | 'cancel'; x: number; y: number; pointer?: number }
  | { type: 'text'; text: string }
  | { type: 'key'; key: 'enter' | 'backspace' | 'tab' | 'escape' | 'up' | 'down' | 'left' | 'right' | 'delete' | 'space' }
  | { type: 'button'; button: 'home' | 'back' | 'lock' | 'volumeUp' | 'volumeDown' | 'rotate' | 'appSwitch' };

/**
 * A device video source. Emits:
 *  - 'frame' (frame: Buffer /* Annex-B access unit *\/, key: boolean)
 *  - 'size'  ({ width, height })
 *  - 'error' (Error), 'end'
 */
export abstract class StreamSource extends EventEmitter {
  width = 0;
  height = 0;
  /** Touches that went down and haven't come up yet, by pointer id. */
  private held = new Map<number, HeldPointer>();
  private holdTimer?: NodeJS.Timeout;
  /** For log lines: which target this source drives. */
  protected label = 'source';

  abstract start(quality: Quality): Promise<void>;
  abstract requestKeyframe(): void;
  /** Sends one event to the target. Callers go through `deliver()` so held touches are tracked. */
  abstract input(ev: InputEvent): void;
  abstract stop(): Promise<void>;

  /**
   * Input from a phone. Tracks which touches are down so `releaseAll()` can lift them if the
   * phone disconnects, goes quiet, or the source stops mid-gesture.
   */
  deliver(ev: InputEvent, owner = '?'): void {
    if (ev.type === 'touch') {
      const pointer = ev.pointer ?? 0;
      const was = this.held.get(pointer);
      if (ev.action === 'down' || (ev.action === 'move' && was)) {
        if (!was) console.error(`[input] ${this.label} down pointer=${pointer} conn=${owner.slice(0, 8)}`);
        this.held.set(pointer, { x: ev.x, y: ev.y, at: Date.now(), owner });
        this.armHoldTimer();
      } else if (ev.action === 'up' || ev.action === 'cancel') {
        if (was) console.error(`[input] ${this.label} ${ev.action} pointer=${pointer} conn=${owner.slice(0, 8)} after ${Date.now() - was.at} ms idle`);
        this.held.delete(pointer);
        if (!this.held.size) this.disarmHoldTimer();
      }
    }
    this.input(ev);
  }

  /** Lifts every held touch (or only `owner`'s) with a cancel through the source's own path. */
  releaseAll(reason: string, owner?: string): number {
    let n = 0;
    for (const [pointer, p] of [...this.held]) {
      if (owner !== undefined && p.owner !== owner) continue;
      this.held.delete(pointer);
      n++;
      console.error(`[input] WARN ${this.label} released pointer=${pointer} conn=${p.owner.slice(0, 8)} by cleanup (${reason})`);
      try {
        this.input({ type: 'touch', action: 'cancel', x: p.x, y: p.y, pointer });
      } catch (e) {
        console.error(`[input] WARN ${this.label} release failed: ${(e as Error).message}`);
      }
    }
    if (!this.held.size) this.disarmHoldTimer();
    return n;
  }

  /** Pointers held right now (tests and diagnostics). */
  heldPointers(): number[] {
    return [...this.held.keys()];
  }

  private armHoldTimer(): void {
    if (this.holdTimer) return;
    liveSources.add(this);
    this.holdTimer = setInterval(() => {
      const now = Date.now();
      for (const [pointer, p] of [...this.held]) {
        if (now - p.at < HOLD_TIMEOUT_MS) continue;
        this.held.delete(pointer);
        console.error(`[input] WARN ${this.label} released pointer=${pointer} conn=${p.owner.slice(0, 8)} by timeout (no event for ${HOLD_TIMEOUT_MS / 1000} s)`);
        try {
          this.input({ type: 'touch', action: 'cancel', x: p.x, y: p.y, pointer });
        } catch {
          /* target gone */
        }
      }
      if (!this.held.size) this.disarmHoldTimer();
    }, 1000);
    this.holdTimer.unref();
  }

  private disarmHoldTimer(): void {
    clearInterval(this.holdTimer);
    this.holdTimer = undefined;
    liveSources.delete(this);
  }

  protected setSize(width: number, height: number): void {
    if (width === this.width && height === this.height) return;
    this.width = width;
    this.height = height;
    this.emit('size', { width, height });
  }
}

/** A touch held this long with no event is lifted (the phone went away mid-gesture). */
export const HOLD_TIMEOUT_MS = 5000;

interface HeldPointer {
  x: number;
  y: number;
  /** Time of the pointer's last event. */
  at: number;
  /** Connection the touch came from. */
  owner: string;
}

/** Sources with held touches, so a dying agent can still lift them. */
const liveSources = new Set<StreamSource>();
process.once('exit', () => {
  for (const s of [...liveSources]) s.releaseAll('agent exit');
});

export const clamp01 = (v: number) => (Number.isFinite(v) ? Math.min(1, Math.max(0, v)) : 0);
