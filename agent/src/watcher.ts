import { watch, type FSWatcher } from 'node:fs';

const IGNORED_SEGMENTS = ['.git/', '.dart_tool/', 'build/', 'node_modules/', 'ios/Pods/', '.gradle/', '.idea/', 'DerivedData/'];

/**
 * Recursive FSEvents watcher (Node's fs.watch on macOS) that debounces bursts of writes into a
 * single callback. Build outputs and VCS internals are ignored.
 */
export class ProjectWatcher {
  private w?: FSWatcher;
  private timer?: NodeJS.Timeout;
  private paused = false;

  constructor(private dir: string, private onChange: () => void, private debounceMs = 400) {}

  start(): void {
    this.w = watch(this.dir, { recursive: true }, (_ev, file) => {
      if (this.paused) return;
      const f = (file ?? '').toString() + '/';
      if (IGNORED_SEGMENTS.some((seg) => f.startsWith(seg) || f.includes('/' + seg))) return;
      clearTimeout(this.timer);
      this.timer = setTimeout(this.onChange, this.debounceMs);
    });
    this.w.on('error', () => this.stop());
  }

  /** Temporarily ignore events (e.g. while we snapshot with a temp index). */
  pause<T>(fn: () => Promise<T>): Promise<T> {
    this.paused = true;
    return fn().finally(() => {
      setTimeout(() => (this.paused = false), 50);
    });
  }

  stop(): void {
    clearTimeout(this.timer);
    this.w?.close();
    this.w = undefined;
  }
}
