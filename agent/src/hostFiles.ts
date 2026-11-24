import { existsSync, readdirSync, readFileSync, realpathSync, statSync } from 'node:fs';
import { basename, dirname, isAbsolute, join, parse, resolve } from 'node:path';
import { homeDir, isWithin } from './paths.js';
import { RpcError } from './rpcError.js';

/**
 * The phone's computer-wide file browser (read-only). macOS/Linux: everything under the home
 * folder. Windows: every drive. Opening a folder as a project still goes through the allowed roots.
 */
export interface HostEntry {
  name: string;
  path: string;
  dir: boolean;
  size?: number;
  hidden?: boolean;
}

export interface HostListing {
  /** '' = the top level (the drives on Windows). */
  path: string;
  /** Where "up" goes; '' = the top level; absent at the top. */
  parent?: string;
  entries: HostEntry[];
}

const WIN = process.platform === 'win32';

function drives(): HostEntry[] {
  const out: HostEntry[] = [];
  for (let c = 65; c <= 90; c++) {
    const root = `${String.fromCharCode(c)}:\\`;
    if (existsSync(root)) out.push({ name: root.slice(0, 2), path: root, dir: true });
  }
  return out;
}

/** Resolves symlinks and refuses paths outside the browsable area. */
export function assertHostPath(p: unknown): string {
  if (typeof p !== 'string' || !p || !isAbsolute(p)) throw new RpcError('BAD_PATH', 'Missing path');
  let real: string;
  try {
    real = realpathSync(resolve(p));
  } catch {
    throw new RpcError('NOT_FOUND', 'That item no longer exists');
  }
  if (!WIN && !isWithin(homeDir(), real)) throw new RpcError('FORBIDDEN', 'Only your home folder can be browsed');
  return real;
}

export function browseHost(path?: string, hidden = false): HostListing {
  if (!path) {
    if (WIN) return { path: '', entries: drives() };
    path = homeDir();
  }
  const real = assertHostPath(path);
  let names: string[];
  try {
    names = readdirSync(real);
  } catch (e: any) {
    if (e?.code === 'ENOTDIR') throw new RpcError('BAD_PATH', 'Not a folder');
    if (e?.code === 'EACCES' || e?.code === 'EPERM') throw new RpcError('FORBIDDEN', 'No permission to open this folder');
    throw e;
  }
  const entries: HostEntry[] = [];
  for (const name of names) {
    const isHidden = name.startsWith('.') || name === 'desktop.ini' || name === '$RECYCLE.BIN' || name === 'System Volume Information';
    if (isHidden && !hidden) continue;
    const full = join(real, name);
    let st;
    try {
      st = statSync(full);
    } catch {
      continue; // broken link or no permission
    }
    const dir = st.isDirectory();
    entries.push({ name, path: full, dir, size: dir ? undefined : st.size, hidden: isHidden || undefined });
  }
  entries.sort((a, b) => (a.dir === b.dir ? a.name.localeCompare(b.name, undefined, { sensitivity: 'base' }) : a.dir ? -1 : 1));
  return { path: real, parent: parentOf(real), entries };
}

function parentOf(real: string): string | undefined {
  if (WIN) return real === parse(real).root ? '' : dirname(real);
  return real === homeDir() ? undefined : dirname(real);
}

export function readHostFile(path: string, maxBytes = 1024 * 1024): { name: string; content: string; truncated: boolean; binary: boolean } {
  const real = assertHostPath(path);
  let buf: Buffer;
  try {
    if (statSync(real).isDirectory()) throw new RpcError('BAD_PATH', 'This is a folder, not a file');
    buf = readFileSync(real);
  } catch (e: any) {
    if (e instanceof RpcError) throw e;
    if (e?.code === 'EACCES' || e?.code === 'EPERM') throw new RpcError('FORBIDDEN', 'No permission to read this file');
    throw e;
  }
  const slice = buf.subarray(0, maxBytes);
  if (slice.includes(0)) return { name: basename(real), content: '', truncated: false, binary: true };
  return { name: basename(real), content: slice.toString('utf8'), truncated: buf.length > maxBytes, binary: false };
}
