import { watch, type FSWatcher } from 'node:fs';

const IGNORED_SEGMENTS = ['.git/', '.dart_tool/', 'build/', 'node_modules/', 'ios/Pods/', '.gradle/', '.idea/', 'DerivedData/'];

/** Longest a steady stream of writes (a log file, a dev server) can hold an update back. */
const MAX_WAIT_MS = 2000;

/**
 * What a path inside a git directory says about the repository: `refs` when commits, branches, tags
 * or a merge/rebase in progress moved, `index` when only staging did, null for everything else
 * (objects, logs, lock files).
 */
export function gitPathKind(rel: string): 'refs' | 'index' | null {
  if (rel.endsWith('.lock')) return null;
  if (rel === 'index') return 'index';
  return /^(HEAD|packed-refs|MERGE_HEAD|CHERRY_PICK_HEAD|REVERT_HEAD|rebase-merge|rebase-apply|(refs|reftable)\/.+)$/.test(rel) ? 'refs' : null;
}

export interface WatcherOptions {
  /**
   * Git directories outside the project: worktrees, submodules, a project in a subfolder of its
   * repository. A `.git` folder in the project itself is always covered.
   */
  gitDirs?: string[];
  debounceMs?: number;
  /** Watching failed and has stopped. */
  onError?: () => void;
}

/**
 * Recursive FSEvents watcher (Node's fs.watch on macOS) that debounces bursts of writes into a
 * single callback. Build outputs are ignored, and of git's own files only those that change what
 * the Changes tab shows count (`refs` tells the callback history moved). Callbacks never overlap.
 */
export class ProjectWatcher {
  private ws: FSWatcher[] = [];
  private timer?: NodeJS.Timeout;
  private firstAt = 0;
  private refs = false;
  private running = false;
  private stopped = false;

  constructor(private dir: string, private onChange: (refs: boolean) => void | Promise<void>, private opts: WatcherOptions = {}) {}

  start(): void {
    this.add(this.dir, (f) => {
      if (f.startsWith('.git/')) return this.gitChange(f.slice(5));
      const d = f + '/';
      if (IGNORED_SEGMENTS.some((seg) => d.startsWith(seg) || d.includes('/' + seg))) return;
      this.schedule(false);
    });
    for (const g of this.opts.gitDirs ?? []) this.add(g, (f) => this.gitChange(f));
  }

  private add(dir: string, onFile: (file: string) => void): void {
    const w = watch(dir, { recursive: true }, (_ev, file) => onFile((file ?? '').toString().replaceAll('\\', '/')));
    this.ws.push(w);
    w.on('error', () => {
      if (this.stopped) return;
      this.stop();
      this.opts.onError?.();
    });
  }

  private gitChange(rel: string): void {
    const kind = gitPathKind(rel);
    if (kind) this.schedule(kind === 'refs');
  }

  private schedule(refs: boolean): void {
    if (this.stopped) return;
    this.refs ||= refs;
    const now = Date.now();
    this.firstAt ||= now;
    clearTimeout(this.timer);
    this.timer = setTimeout(() => void this.fire(), Math.max(0, Math.min(this.opts.debounceMs ?? 400, this.firstAt + MAX_WAIT_MS - now)));
  }

  private async fire(): Promise<void> {
    if (this.running) return; // runs again when the current callback ends (firstAt is still set)
    this.running = true;
    const refs = this.refs;
    this.refs = false;
    this.firstAt = 0;
    try {
      await this.onChange(refs);
    } catch {
      // the next change tries again
    } finally {
      this.running = false;
      if (this.firstAt) this.schedule(false);
    }
  }

  stop(): void {
    this.stopped = true;
    clearTimeout(this.timer);
    for (const w of this.ws) w.close();
    this.ws = [];
  }
}
