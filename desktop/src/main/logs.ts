import { closeSync, openSync, readSync, statSync, watch, type FSWatcher } from 'node:fs';
import { readFile } from 'node:fs/promises';
import { dirname } from 'node:path';

/**
 * Follows the agent's log file: emits what was appended since the last read. Handles the file
 * being truncated or recreated (a reinstall) by starting over from its beginning.
 */
export class LogTail {
  private pos = 0;
  private watcher?: FSWatcher;
  private poll?: NodeJS.Timeout;

  constructor(readonly file: string) {}

  async last(lines: number): Promise<string> {
    const txt = await readFile(this.file, 'utf8').catch(() => '');
    return txt.split(/\r?\n/).slice(-lines).join('\n');
  }

  start(onText: (text: string) => void): void {
    this.stop();
    this.pos = this.size();
    const check = () => {
      const size = this.size();
      if (size < this.pos) this.pos = 0;
      if (size === this.pos) return;
      const len = Math.min(size - this.pos, 1024 * 1024);
      let fd: number | undefined;
      try {
        fd = openSync(this.file, 'r');
        const buf = Buffer.alloc(len);
        readSync(fd, buf, 0, len, this.pos);
        this.pos += len;
        onText(buf.toString('utf8'));
      } catch {
        /* rotated mid-read */
      } finally {
        if (fd !== undefined) closeSync(fd);
      }
    };
    try {
      // Watch the folder: the file may not exist yet, and watching it directly misses re-creation.
      this.watcher = watch(dirname(this.file), () => check());
    } catch {
      /* folder missing; the poll below still works */
    }
    // fs.watch can miss events (network homes, some Windows setups): poll as well.
    this.poll = setInterval(check, 1500);
  }

  stop(): void {
    this.watcher?.close();
    this.watcher = undefined;
    clearInterval(this.poll);
  }

  private size(): number {
    try {
      return statSync(this.file).size;
    } catch {
      return 0;
    }
  }
}
