import { existsSync, openSync, readSync, closeSync, readdirSync, realpathSync, statSync } from 'node:fs';
import { homedir } from 'node:os';
import { basename, join, resolve, sep } from 'node:path';
import type { DatabaseSync } from 'node:sqlite';
import { addAllowedRoot, expandHome, saveConfig, type RiftConfig } from './config.js';
import { detectFramework } from './frameworks.js';
import { assertHostPath } from './hostFiles.js';
import { homeDir, isWithin } from './paths.js';
import { run, runOk, TOOLS } from './proc.js';
import { RpcError } from './rpcError.js';
import { gradleRoot, reactNativeFlavor, xcodeContainer } from './runners/detect.js';

export interface ProjectInfo {
  path: string;
  name: string;
  kind: 'flutter' | 'react-native' | 'native' | 'web' | 'node' | 'git' | 'folder';
  branch?: string;
  dirty?: boolean;
  lastOpened?: number;
  lastSessionId?: string;
  source: 'recent' | 'claude' | 'scan';
}

/** Checked in order; the first match wins (a Flutter app has ios/ and android/ folders too). */
const MARKERS: Array<[(dir: string) => boolean, ProjectInfo['kind']]> = [
  [(d) => existsSync(join(d, 'pubspec.yaml')), 'flutter'],
  [(d) => reactNativeFlavor(d) !== null, 'react-native'],
  // Before `native`: a Spring Boot project has a settings.gradle too.
  [(d) => detectFramework(d) !== undefined, 'web'],
  [(d) => xcodeContainer(d) !== null || gradleRoot(d) !== null, 'native'],
  [(d) => existsSync(join(d, 'package.json')), 'node'],
  [(d) => existsSync(join(d, '.git')), 'git'],
];

export class Projects {
  constructor(private db: DatabaseSync, private cfg: RiftConfig, private save: (cfg: RiftConfig) => void = saveConfig) {}

  private roots(): string[] {
    return this.cfg.allowedRoots
      .map((r) => resolve(expandHome(r)))
      .filter((r) => existsSync(r))
      .map((r) => realpathSync(r));
  }

  /** Resolves symlinks and refuses anything outside the allowed roots. */
  assertAllowed(p: string): string {
    if (typeof p !== 'string' || !p) throw new RpcError('BAD_PATH', 'Missing path');
    const abs = resolve(expandHome(p));
    let real: string;
    try {
      real = realpathSync(abs);
    } catch {
      throw new RpcError('NOT_FOUND', `No such folder: ${abs}`);
    }
    const ok = this.roots().some((root) => isWithin(root, real));
    if (!ok) throw new RpcError('FORBIDDEN', `Outside allowed folders: ${real}`);
    return real;
  }

  /**
   * Where a Claude session may run: a project folder, or exactly the home folder for free chats.
   * Only session methods use this; files, changes and git stay limited to `assertAllowed`.
   */
  assertSessionDir(p: string): string {
    if (typeof p === 'string' && p) {
      try {
        if (realpathSync(resolve(expandHome(p))) === homeDir()) return homeDir();
      } catch {
        /* fall through to the normal check and its error */
      }
    }
    return this.assertAllowed(p);
  }

  isAllowed(p: string): boolean {
    try {
      this.assertAllowed(p);
      return true;
    } catch {
      return false;
    }
  }

  /** The user picked this folder: from now on Rift may open it. */
  allow(p: string): string {
    const real = assertHostPath(p);
    if (!this.isAllowed(real)) {
      if (!addAllowedRoot(this.cfg, real)) throw new RpcError('FORBIDDEN', 'Pick a folder inside your home folder or a drive, not the top level');
      this.save(this.cfg);
    }
    return this.assertAllowed(real);
  }

  kindOf(dir: string): ProjectInfo['kind'] | null {
    for (const [test, kind] of MARKERS) if (test(dir)) return kind;
    return null;
  }

  /** Recents first, then folders Claude Code has worked in, then a shallow scan of the roots. */
  async list(): Promise<ProjectInfo[]> {
    const out = new Map<string, ProjectInfo>();
    const recents = this.db.prepare('SELECT * FROM projects ORDER BY last_opened DESC').all() as any[];
    for (const r of recents) {
      if (!existsSync(r.path) || !this.isAllowed(r.path)) continue;
      out.set(r.path, this.basic(r.path, 'recent', r.last_opened, r.last_session_id));
    }
    for (const p of claudeProjectDirs()) {
      if (out.has(p) || !existsSync(p) || !this.isAllowed(p) || !this.kindOf(p)) continue;
      out.set(p, this.basic(p, 'claude'));
    }
    for (const root of this.roots()) {
      for (const entry of safeReaddir(root)) {
        const p = join(root, entry);
        if (entry.startsWith('.') || out.has(p) || !isDir(p) || !this.kindOf(p)) continue;
        out.set(p, this.basic(p, 'scan'));
      }
    }
    const list = [...out.values()];
    await Promise.all(list.map((p) => this.addGitInfo(p)));
    return list;
  }

  private basic(path: string, source: ProjectInfo['source'], lastOpened?: number, lastSessionId?: string): ProjectInfo {
    return { path, name: basename(path), kind: this.kindOf(path) ?? 'folder', source, lastOpened, lastSessionId: lastSessionId ?? undefined };
  }

  private async addGitInfo(p: ProjectInfo): Promise<void> {
    if (!existsSync(join(p.path, '.git'))) return;
    const [branch, status] = await Promise.all([
      run(TOOLS.git, ['-C', p.path, 'rev-parse', '--abbrev-ref', 'HEAD']),
      run(TOOLS.git, ['-C', p.path, 'status', '--porcelain', '--untracked-files=normal']),
    ]);
    if (branch.code === 0) p.branch = branch.stdout.trim();
    if (status.code === 0) p.dirty = status.stdout.trim().length > 0;
  }

  open(path: string): ProjectInfo {
    const real = this.assertAllowed(path);
    if (!isDir(real)) throw new RpcError('BAD_PATH', 'Not a folder');
    this.db
      .prepare('INSERT INTO projects(path, last_opened) VALUES(?, ?) ON CONFLICT(path) DO UPDATE SET last_opened = excluded.last_opened')
      .run(real, Date.now());
    const row = this.db.prepare('SELECT * FROM projects WHERE path = ?').get(real) as any;
    return this.basic(real, 'recent', row.last_opened, row.last_session_id);
  }

  setLastSession(path: string, sessionId: string): void {
    // The home folder (free chats) has no row from `open`; insert one. `list` skips it because
    // home is never an allowed root.
    this.db
      .prepare('INSERT INTO projects(path, last_opened, last_session_id) VALUES(?, ?, ?) ON CONFLICT(path) DO UPDATE SET last_session_id = excluded.last_session_id')
      .run(path, Date.now(), sessionId);
  }

  lastSession(path: string): string | undefined {
    const row = this.db.prepare('SELECT last_session_id FROM projects WHERE path = ?').get(path) as any;
    return row?.last_session_id ?? undefined;
  }

  /** Folders (not files) under an allowed root, for the "Open folder" browser. */
  browse(path?: string): { path: string; parent?: string; entries: Array<{ name: string; path: string; kind: ProjectInfo['kind'] | null }> } {
    if (!path) {
      return { path: '', entries: this.roots().map((r) => ({ name: r.replace(homedir(), '~'), path: r, kind: this.kindOf(r) })) };
    }
    const real = this.assertAllowed(path);
    const entries = safeReaddir(real)
      .filter((n) => !n.startsWith('.') && isDir(join(real, n)))
      .sort((a, b) => a.localeCompare(b))
      .map((n) => ({ name: n, path: join(real, n), kind: this.kindOf(join(real, n)) }));
    const parent = resolve(real, '..');
    return { path: real, parent: this.isAllowed(parent) ? parent : '', entries };
  }

  async createFlutter(root: string, name: string): Promise<ProjectInfo> {
    if (!/^[a-z][a-z0-9_]{0,63}$/.test(name)) throw new RpcError('BAD_NAME', 'Use lowercase letters, digits and _ (Dart package name)');
    const dir = join(this.assertAllowed(root), name);
    if (existsSync(dir)) throw new RpcError('EXISTS', 'Folder already exists');
    await runOk(TOOLS.flutter, ['create', '--project-name', name, dir], { timeout: 300_000 });
    await run(TOOLS.git, ['-C', dir, 'init', '-b', 'main']);
    return this.open(dir);
  }

  /** Into any folder the user can browse to. Only the new project becomes allowed, not all of `root`. */
  async clone(root: string, url: string, name?: string): Promise<ProjectInfo> {
    if (!/^(https:\/\/|git@)[\w.@:/~-]+$/.test(url)) throw new RpcError('BAD_URL', 'Use an https:// or git@ URL');
    const folder = name ?? basename(url).replace(/\.git$/, '');
    if (!/^[\w.-]+$/.test(folder) || folder.startsWith('.')) throw new RpcError('BAD_NAME', 'Invalid folder name');
    const dir = join(this.isAllowed(root) ? this.assertAllowed(root) : assertHostPath(root), folder);
    if (existsSync(dir)) throw new RpcError('EXISTS', 'Folder already exists');
    await runOk(TOOLS.git, ['clone', '--', url, dir], { timeout: 600_000 });
    if (!this.isAllowed(dir)) this.allow(dir);
    return this.open(dir);
  }
}

/** Real cwd of each project Claude Code has a transcript for (read from the first transcript line with a cwd). */
export function claudeProjectDirs(base = join(homedir(), '.claude', 'projects')): string[] {
  const dirs = new Set<string>();
  for (const d of safeReaddir(base)) {
    const folder = join(base, d);
    const files = safeReaddir(folder).filter((f) => f.endsWith('.jsonl'));
    for (const f of files.slice(0, 3)) {
      const cwd = readCwd(join(folder, f));
      if (cwd) {
        dirs.add(cwd);
        break;
      }
    }
  }
  return [...dirs];
}

function readCwd(file: string): string | undefined {
  let fd: number | undefined;
  try {
    fd = openSync(file, 'r');
    const buf = Buffer.alloc(64 * 1024);
    const n = readSync(fd, buf, 0, buf.length, 0);
    const m = /"cwd":"((?:[^"\\]|\\.)*)"/.exec(buf.subarray(0, n).toString('utf8'));
    return m ? JSON.parse(`"${m[1]}"`) : undefined;
  } catch {
    return undefined;
  } finally {
    if (fd !== undefined) closeSync(fd);
  }
}

function safeReaddir(p: string): string[] {
  try {
    return readdirSync(p);
  } catch {
    return [];
  }
}

function isDir(p: string): boolean {
  try {
    return statSync(p).isDirectory();
  } catch {
    return false;
  }
}
