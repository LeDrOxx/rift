import { existsSync, mkdirSync, readdirSync, readFileSync, realpathSync, statSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { basename, dirname, isAbsolute, join, parse, resolve } from 'node:path';
import { homeDir, isWithin } from './paths.js';
import { RpcError } from './rpcError.js';

/**
 * The phone's computer-wide file browser. It only reads, except for making new folders. macOS/Linux: everything under the home
 * folder. Windows: every drive. Picking a folder there adds it to the allowed roots,
 * which projects are checked against.
 */
export interface HostEntry {
  name: string;
  path: string;
  dir: boolean;
  size?: number;
  hidden?: boolean;
  /** What kind of project a folder is, when asked for. */
  kind?: string;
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

/**
 * `\\server\share`: on Windows, just looking at one signs in to that server. Chats load the images
 * Claude's text names, so that must not reach the network. (Mapped drives have a letter.)
 */
export const isNetworkPath = (p: string): boolean => /^[\\/]{2}/.test(p);

function realPath(p: unknown): string {
  if (typeof p !== 'string' || !p || !isAbsolute(p)) throw new RpcError('BAD_PATH', 'Missing path');
  if (WIN && isNetworkPath(p)) throw new RpcError('FORBIDDEN', "Files on network shares can't be opened");
  try {
    return realpathSync(resolve(p));
  } catch {
    throw new RpcError('NOT_FOUND', 'That item no longer exists');
  }
}

/** The computer's temporary folders, symlinks resolved (macOS has a per-user one besides /tmp). */
function tempDirs(): string[] {
  const out: string[] = [];
  for (const d of WIN ? [tmpdir()] : [tmpdir(), '/tmp']) {
    try {
      const real = realpathSync(d);
      if (real !== parse(real).root) out.push(real);
    } catch {
      // no such folder
    }
  }
  return out;
}

/** Resolves symlinks and refuses paths outside the browsable area. */
export function assertHostPath(p: unknown): string {
  const real = realPath(p);
  if (!WIN && !isWithin(homeDir(), real)) throw new RpcError('FORBIDDEN', 'Only your home folder can be browsed');
  return real;
}

/**
 * A path whose contents can be read: the browsable area, plus the temporary folders, where Claude
 * leaves screenshots and other files it shows in the chat. Those can't be browsed or opened as projects.
 */
export function assertReadablePath(p: unknown): string {
  const real = realPath(p);
  if (WIN || isWithin(homeDir(), real) || tempDirs().some((d) => isWithin(d, real))) return real;
  throw new RpcError('FORBIDDEN', 'Only files in your home folder or the temporary folder can be opened');
}

/** Looking inside these makes macOS ask the user for permission, so they aren't until they're opened. */
const PRIVATE = new Set(['Desktop', 'Documents', 'Downloads', 'Library', 'Movies', 'Music', 'Pictures']);

/** With [kindOf], only folders, each with its kind of project (for picking a folder). */
export function browseHost(path?: string, hidden = false, kindOf?: (dir: string) => string | null): HostListing {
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
    if (kindOf && !dir) continue;
    const kind = kindOf && !(real === homeDir() && PRIVATE.has(name)) ? (kindOf(full) ?? undefined) : undefined;
    entries.push({ name, path: full, dir, size: dir ? undefined : st.size, hidden: isHidden || undefined, kind });
  }
  entries.sort((a, b) => (a.dir === b.dir ? a.name.localeCompare(b.name, undefined, { sensitivity: 'base' }) : a.dir ? -1 : 1));
  return { path: real, parent: parentOf(real), entries };
}

/** Makes an empty folder in [parent], an already-checked real path, and returns its path. */
export function makeFolder(parent: string, name: unknown): string {
  const n = typeof name === 'string' ? name.trim() : '';
  if (!n || n === '.' || n === '..' || Buffer.byteLength(n) > 255) throw new RpcError('BAD_NAME', 'Give the folder a name');
  // The strict list everywhere: these names break on Windows, or when a project moves there.
  if (/[/\\:*?"<>|\x00-\x1f]/.test(n)) throw new RpcError('BAD_NAME', 'A folder name can\'t contain / \\ : * ? " < > |');
  if (n.endsWith('.') || (WIN && /^(con|prn|aux|nul|com\d|lpt\d)(\.|$)/i.test(n))) throw new RpcError('BAD_NAME', "That name can't be used for a folder");
  const full = join(parent, n);
  try {
    mkdirSync(full);
  } catch (e: any) {
    if (e?.code === 'EEXIST') throw new RpcError('EXISTS', `"${n}" already exists here`);
    if (e?.code === 'EACCES' || e?.code === 'EPERM' || e?.code === 'EROFS') throw new RpcError('FORBIDDEN', 'No permission to make a folder here');
    if (e?.code === 'ENOENT' || e?.code === 'ENOTDIR') throw new RpcError('NOT_FOUND', 'That folder no longer exists');
    throw e;
  }
  return full;
}

function parentOf(real: string): string | undefined {
  if (WIN) return real === parse(real).root ? '' : dirname(real);
  return real === homeDir() ? undefined : dirname(real);
}

export function readHostFile(path: string, maxBytes = 1024 * 1024): { name: string; content: string; truncated: boolean; binary: boolean } {
  const real = assertReadablePath(path);
  let buf: Buffer;
  try {
    const st = statSync(real);
    if (st.isDirectory()) throw new RpcError('BAD_PATH', 'This is a folder, not a file');
    // Reading a pipe would block the agent.
    if (!st.isFile()) throw new RpcError('BAD_PATH', "This isn't a regular file");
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
