import path from 'node:path';
import { realpathSync } from 'node:fs';
import { homedir } from 'node:os';

/**
 * True when `child` is `parent` or inside it. Windows paths compare case-insensitively (drive
 * letters and NTFS names), so `C:\Users\x\proj` and `c:\users\x\Proj\src` match there.
 */
export function isWithin(parent: string, child: string, p: typeof path.posix = path): boolean {
  const win = p.sep === '\\';
  const norm = (s: string) => (win ? s.toLowerCase() : s);
  const a = norm(p.resolve(parent));
  const b = norm(p.resolve(child));
  return a === b || b.startsWith(a.endsWith(p.sep) ? a : a + p.sep);
}

/** The home folder (symlinks resolved): free chats run there, outside any project. */
export function homeDir(): string {
  try {
    return realpathSync(homedir());
  } catch {
    return homedir();
  }
}
