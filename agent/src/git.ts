import { mkdtempSync, rmSync, existsSync, readFileSync, statSync, unlinkSync, readdirSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, relative, resolve, sep } from 'node:path';
import { isWithin } from './paths.js';
import { run, runOk, TOOLS, toolEnv } from './proc.js';
import { RpcError } from './rpcError.js';

const EMPTY_TREE = '4b825dc642cb6eb9a060e54bf8d69288fbee4904';
const MAX_DIFF_BYTES = 2 * 1024 * 1024;

export interface ChangedFile {
  path: string;
  status: 'M' | 'A' | 'D' | 'R' | 'T' | 'U' | '?';
  oldPath?: string;
  added: number | null; // null = binary
  removed: number | null;
}

const git = (cwd: string, args: string[], env?: NodeJS.ProcessEnv) => run(TOOLS.git, ['-C', cwd, ...args], env ? { env } : {});

export async function isRepo(cwd: string): Promise<boolean> {
  return (await git(cwd, ['rev-parse', '--is-inside-work-tree'])).stdout.trim() === 'true';
}

/**
 * Git directories that live outside `cwd`: for a worktree or submodule its own and the shared one,
 * for a subfolder of a repository the parent's `.git`. Empty when `.git` is a folder in `cwd`.
 */
export async function externalGitDirs(cwd: string): Promise<string[]> {
  if (statSync(join(cwd, '.git'), { throwIfNoEntry: false })?.isDirectory()) return [];
  const r = await git(cwd, ['rev-parse', '--git-dir', '--git-common-dir']);
  if (r.code !== 0) return [];
  return [...new Set(r.stdout.split(/\r?\n/).filter(Boolean).map((d) => resolve(cwd, d)))];
}

/** The checked-out branch, the short commit id when detached, null outside a repository. */
export async function currentBranch(cwd: string): Promise<string | null> {
  const b = await git(cwd, ['symbolic-ref', '--short', '-q', 'HEAD']);
  if (b.code === 0) return b.stdout.trim();
  const h = await git(cwd, ['rev-parse', '--short', '--verify', '-q', 'HEAD']);
  return h.code === 0 ? h.stdout.trim() : null;
}

async function headOrEmpty(cwd: string): Promise<string> {
  const r = await git(cwd, ['rev-parse', '--verify', '-q', 'HEAD']);
  return r.code === 0 ? 'HEAD' : EMPTY_TREE;
}

/** Splits `git diff --name-status -z` output into entries. */
export function parseNameStatusZ(out: string): Array<{ status: string; path: string; oldPath?: string }> {
  const parts = out.split('\0').filter((s) => s.length > 0);
  const res: Array<{ status: string; path: string; oldPath?: string }> = [];
  for (let i = 0; i < parts.length; ) {
    const status = parts[i++];
    if (status.startsWith('R') || status.startsWith('C')) {
      const oldPath = parts[i++];
      const path = parts[i++];
      res.push({ status: status[0], path, oldPath });
    } else {
      res.push({ status: status[0], path: parts[i++] });
    }
  }
  return res;
}

/** Parses `git diff --numstat -z`. Renames appear as "a\tb\t\0old\0new\0". */
export function parseNumstatZ(out: string): Map<string, { added: number | null; removed: number | null }> {
  const map = new Map<string, { added: number | null; removed: number | null }>();
  const parts = out.split('\0');
  for (let i = 0; i < parts.length; i++) {
    const p = parts[i];
    if (!p) continue;
    const m = /^(-|\d+)\t(-|\d+)\t(.*)$/.exec(p);
    if (!m) continue;
    const stat = { added: m[1] === '-' ? null : Number(m[1]), removed: m[2] === '-' ? null : Number(m[2]) };
    if (m[3] === '') {
      // rename: next two entries are old and new path
      i += 2;
      map.set(parts[i], stat);
    } else {
      map.set(m[3], stat);
    }
  }
  return map;
}

function countLines(file: string): number | null {
  try {
    const st = statSync(file);
    if (!st.isFile() || st.size > MAX_DIFF_BYTES) return null;
    const buf = readFileSync(file);
    if (buf.includes(0)) return null;
    if (buf.length === 0) return 0;
    let n = 0;
    for (const b of buf) if (b === 10) n++;
    return buf[buf.length - 1] === 10 ? n : n + 1;
  } catch {
    return null;
  }
}

/** All uncommitted changes (staged + unstaged + untracked) relative to HEAD. */
export async function status(cwd: string): Promise<ChangedFile[]> {
  const base = await headOrEmpty(cwd);
  const [ns, num, untracked] = await Promise.all([
    git(cwd, ['diff', base, '--name-status', '-z', '-M']),
    git(cwd, ['diff', base, '--numstat', '-z', '-M']),
    git(cwd, ['ls-files', '--others', '--exclude-standard', '-z']),
  ]);
  const stats = parseNumstatZ(num.stdout);
  const files: ChangedFile[] = parseNameStatusZ(ns.stdout).map((e) => ({
    path: e.path,
    oldPath: e.oldPath,
    status: e.status as ChangedFile['status'],
    added: stats.get(e.path)?.added ?? null,
    removed: stats.get(e.path)?.removed ?? null,
  }));
  for (const p of untracked.stdout.split('\0').filter(Boolean)) {
    files.push({ path: p, status: '?', added: countLines(join(cwd, p)), removed: 0 });
  }
  return files.sort((a, b) => a.path.localeCompare(b.path));
}

/**
 * Snapshot of the whole working tree (tracked + untracked, honouring .gitignore) as a tree object,
 * written through a temporary index so the user's real index is never touched.
 */
export async function snapshot(cwd: string): Promise<string> {
  const dir = mkdtempSync(join(tmpdir(), 'rift-idx-'));
  try {
    const env = { ...toolEnv(), GIT_INDEX_FILE: join(dir, 'index') };
    const base = await headOrEmpty(cwd);
    if (base === 'HEAD') await git(cwd, ['read-tree', 'HEAD'], env);
    const add = await git(cwd, ['add', '-A'], env);
    if (add.code !== 0) throw new Error(add.stderr);
    return (await runOk(TOOLS.git, ['-C', cwd, 'write-tree'], { env })).trim();
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

const OID = /^[0-9a-f]{7,64}$/;

/** Object ids only (commit or tree hashes): nothing a git option could be smuggled through. */
export function assertOid(id: unknown): string {
  if (typeof id !== 'string' || !OID.test(id)) throw new RpcError('BAD_TREE', 'Bad commit or snapshot id');
  return id;
}

/** Changes between two snapshot trees or commits (e.g. before/after one prompt). */
export async function changesBetween(cwd: string, from: string, to: string): Promise<ChangedFile[]> {
  const a = assertOid(from);
  const b = assertOid(to);
  const [ns, num] = await Promise.all([
    git(cwd, ['diff', a, b, '--name-status', '-z', '-M']),
    git(cwd, ['diff', a, b, '--numstat', '-z', '-M']),
  ]);
  const stats = parseNumstatZ(num.stdout);
  return parseNameStatusZ(ns.stdout).map((e) => ({
    path: e.path,
    oldPath: e.oldPath,
    status: e.status as ChangedFile['status'],
    added: stats.get(e.path)?.added ?? null,
    removed: stats.get(e.path)?.removed ?? null,
  }));
}

// ---- history graph ------------------------------------------------------------------------------

/**
 * How one commit row is drawn. Columns are lanes, left to right. `ins` are lanes that end at this
 * commit's dot (lines from the row top), `pass` are lanes that run straight through, `outs` are the
 * lanes its parents continue in (lines to the row bottom).
 */
export interface GraphRow {
  col: number;
  ins: number[];
  pass: number[];
  outs: number[];
}

export interface CommitRef {
  name: string;
  kind: 'branch' | 'remote' | 'tag';
  /** The checked-out branch (or `HEAD` when detached). */
  current?: boolean;
}

export interface Commit {
  sha: string;
  parents: string[];
  author: string;
  /** Author time, ms since epoch. */
  ts: number;
  subject: string;
  refs: CommitRef[];
  graph: GraphRow;
}

/** Assigns lanes to commits given newest-first, parents-after-children order (`git log --topo-order`). */
export function layoutGraph(commits: Array<{ sha: string; parents: string[] }>): GraphRow[] {
  const lanes: Array<string | null> = [];
  const free = () => {
    const i = lanes.indexOf(null);
    return i < 0 ? lanes.length : i;
  };
  return commits.map((c) => {
    const ins: number[] = [];
    lanes.forEach((s, i) => {
      if (s === c.sha) ins.push(i);
    });
    const pass: number[] = [];
    lanes.forEach((s, i) => {
      if (s !== null && s !== c.sha) pass.push(i);
    });
    const col = ins.length ? ins[0] : free();
    for (const i of ins) lanes[i] = null;
    const outs: number[] = [];
    c.parents.forEach((p, k) => {
      let j = lanes.indexOf(p); // another branch already waits for this parent: join its lane
      if (j < 0) {
        j = k === 0 ? col : free();
        lanes[j] = p;
      }
      outs.push(j);
    });
    while (lanes.length && lanes[lanes.length - 1] === null) lanes.pop();
    return { col, ins, pass, outs };
  });
}

const LOG_FORMAT = '%x1e%H%x1f%P%x1f%an%x1f%at%x1f%s%x1f%D';

/** Parses `git log` output made with LOG_FORMAT (graph not yet laid out). */
export function parseLog(out: string, remotes: Set<string> = new Set()): Array<Omit<Commit, 'graph'>> {
  const res: Array<Omit<Commit, 'graph'>> = [];
  for (const rec of out.split('\x1e')) {
    const f = rec.replace(/^\n+/, '').split('\x1f');
    if (f.length < 6 || !OID.test(f[0])) continue;
    const refs: CommitRef[] = [];
    for (const raw of f[5].split(',').map((s) => s.trim()).filter(Boolean)) {
      if (raw.startsWith('tag: ')) refs.push({ name: raw.slice(5), kind: 'tag' });
      else if (raw === 'HEAD') refs.push({ name: 'HEAD', kind: 'branch', current: true });
      else if (raw.startsWith('HEAD -> ')) refs.push({ name: raw.slice(8), kind: 'branch', current: true });
      else if (raw.endsWith('/HEAD')) continue; // origin/HEAD is noise
      else refs.push({ name: raw, kind: remotes.has(raw.split('/')[0]) && raw.includes('/') ? 'remote' : 'branch' });
    }
    res.push({
      sha: f[0],
      parents: f[1].split(' ').filter(Boolean),
      author: f[2],
      ts: Number(f[3]) * 1000,
      subject: f[4],
      refs,
    });
  }
  return res;
}

/** Newest commits of every branch, tag and remote branch, with a lane layout for drawing the tree. */
export async function log(cwd: string, limit = 200): Promise<{ commits: Commit[]; hasMore: boolean }> {
  const n = Math.max(1, Math.min(Math.floor(limit) || 200, 1000));
  const remotes = new Set((await git(cwd, ['remote'])).stdout.split('\n').map((s) => s.trim()).filter(Boolean));
  // Branches, tags, remotes and HEAD, but not refs/stash (stash commits would show up as dots).
  const r = await git(cwd, ['log', '--branches', '--tags', '--remotes', 'HEAD', '--topo-order', `--max-count=${n + 1}`, `--format=${LOG_FORMAT}`]);
  if (r.code !== 0) return { commits: [], hasMore: false }; // no commits yet
  const all = parseLog(r.stdout, remotes);
  const hasMore = all.length > n;
  const page = all.slice(0, n);
  const rows = layoutGraph(page);
  return { commits: page.map((c, i) => ({ ...c, graph: rows[i] })), hasMore };
}

/** Files one commit changed (against its first parent; the empty tree for a root commit). */
export async function commitFiles(cwd: string, sha: string): Promise<{ from: string; to: string; message: string; files: ChangedFile[] }> {
  const to = assertOid(sha);
  const p = await git(cwd, ['rev-parse', '--verify', '-q', `${to}^{commit}`]);
  if (p.code !== 0) throw new RpcError('NOT_FOUND', 'No such commit');
  const parent = await git(cwd, ['rev-parse', '--verify', '-q', `${to}^`]);
  const from = parent.code === 0 ? parent.stdout.trim() : EMPTY_TREE;
  const message = (await git(cwd, ['log', '-1', '--format=%B', to])).stdout.trimEnd();
  return { from, to: p.stdout.trim(), message, files: await changesBetween(cwd, from, p.stdout.trim()) };
}

/** Validates a repo-relative path (no escaping the project). */
export function safeRel(cwd: string, file: string): string {
  if (typeof file !== 'string' || !file || file.includes('\0')) throw new RpcError('BAD_PATH', 'Bad file path');
  const abs = resolve(cwd, file);
  if (!isWithin(cwd, abs)) throw new RpcError('FORBIDDEN', 'Path escapes the project');
  // Forward slashes everywhere: git output, the protocol and the app all use them (Windows too).
  return relative(cwd, abs).split(sep).join('/');
}

/** Unified diff for one file. Without trees: working tree vs HEAD (untracked = all added). */
export async function fileDiff(cwd: string, file: string, from?: string, to?: string): Promise<{ diff: string; truncated: boolean }> {
  const rel = safeRel(cwd, file);
  let r;
  if (from && to) {
    r = await git(cwd, ['diff', '--no-color', '-M', assertOid(from), assertOid(to), '--', rel]);
  } else {
    const tracked = (await git(cwd, ['ls-files', '--error-unmatch', '--', rel])).code === 0;
    const base = await headOrEmpty(cwd);
    r = tracked || !existsSync(join(cwd, rel))
      ? await git(cwd, ['diff', '--no-color', '-M', base, '--', rel])
      : await git(cwd, ['diff', '--no-color', '--no-index', '--', '/dev/null', rel]); // exits 1 when different
  }
  const truncated = r.stdout.length > MAX_DIFF_BYTES;
  return { diff: truncated ? r.stdout.slice(0, MAX_DIFF_BYTES) : r.stdout, truncated };
}

/** Reverts one file to HEAD (deleting it if untracked). Caller snapshots first so it can be undone. */
export async function discard(cwd: string, file: string): Promise<void> {
  const rel = safeRel(cwd, file);
  const tracked = (await git(cwd, ['cat-file', '-e', `HEAD:${rel}`])).code === 0;
  if (tracked) {
    await runOk(TOOLS.git, ['-C', cwd, 'restore', '--source=HEAD', '--staged', '--worktree', '--', rel]);
  } else {
    await git(cwd, ['rm', '--cached', '-q', '--ignore-unmatch', '--', rel]);
    const abs = join(cwd, rel);
    if (existsSync(abs) && statSync(abs).isFile()) unlinkSync(abs);
  }
}

/** Restores one file from a snapshot tree (undo of a discard). */
export async function restoreFrom(cwd: string, tree: string, file: string): Promise<void> {
  const rel = safeRel(cwd, file);
  if (!/^[0-9a-f]{40,64}$/.test(tree)) throw new RpcError('BAD_TREE', 'Bad snapshot id');
  await runOk(TOOLS.git, ['-C', cwd, 'restore', `--source=${tree}`, '--worktree', '--', rel]);
}

export async function commit(cwd: string, message: string, files?: string[]): Promise<string> {
  if (!message.trim()) throw new RpcError('BAD_MESSAGE', 'Commit message is empty');
  if (files?.length) await runOk(TOOLS.git, ['-C', cwd, 'add', '-A', '--', ...files.map((f) => safeRel(cwd, f))]);
  else await runOk(TOOLS.git, ['-C', cwd, 'add', '-A']);
  await runOk(TOOLS.git, ['-C', cwd, 'commit', '-m', message]);
  return (await runOk(TOOLS.git, ['-C', cwd, 'rev-parse', '--short', 'HEAD'])).trim();
}

/** `force` uses --force-with-lease: it won't overwrite commits someone else pushed meanwhile. */
export async function push(cwd: string, force = false): Promise<string> {
  const r = await git(cwd, force ? ['push', '--force-with-lease'] : ['push']);
  if (r.code !== 0) {
    const out = (r.stderr || r.stdout).trim();
    // After a reset or reword the remote has commits we no longer do.
    const rejected = /non-fast-forward|\[rejected\]|fetch first/.test(out);
    throw new RpcError(rejected ? 'PUSH_REJECTED' : 'PUSH_FAILED', out);
  }
  return (r.stderr || r.stdout).trim();
}

export async function init(cwd: string): Promise<void> {
  await runOk(TOOLS.git, ['-C', cwd, 'init', '-b', 'main']);
}

const TREE_IGNORE = new Set(['.git', '.dart_tool', 'build', 'node_modules', 'Pods', '.gradle', '.idea', '.DS_Store']);

export function listDir(cwd: string, sub = ''): Array<{ name: string; path: string; dir: boolean; size?: number }> {
  const rel = sub ? safeRel(cwd, sub) : '';
  const abs = join(cwd, rel);
  return readdirSync(abs, { withFileTypes: true })
    .filter((e) => !TREE_IGNORE.has(e.name))
    .map((e) => {
      const p = rel ? `${rel}/${e.name}` : e.name;
      const dir = e.isDirectory();
      return { name: e.name, path: p, dir, size: dir ? undefined : safeSize(join(abs, e.name)) };
    })
    .sort((a, b) => (a.dir === b.dir ? a.name.localeCompare(b.name) : a.dir ? -1 : 1));
}

function safeSize(p: string): number | undefined {
  try {
    return statSync(p).size;
  } catch {
    return undefined;
  }
}

export function readText(cwd: string, file: string, maxBytes = 1024 * 1024): { content: string; truncated: boolean; binary: boolean } {
  const rel = safeRel(cwd, file);
  let buf: Buffer;
  try {
    buf = readFileSync(join(cwd, rel));
  } catch (e: any) {
    if (e?.code === 'ENOENT' || e?.code === 'ENOTDIR') throw new RpcError('NOT_FOUND', `${rel} no longer exists`);
    if (e?.code === 'EISDIR') throw new RpcError('BAD_PATH', `${rel} is a folder, not a file`);
    if (e?.code === 'EACCES' || e?.code === 'EPERM') throw new RpcError('BAD_PATH', `No permission to read ${rel}`);
    throw e;
  }
  const slice = buf.subarray(0, maxBytes);
  if (slice.includes(0)) return { content: '', truncated: false, binary: true };
  return { content: slice.toString('utf8'), truncated: buf.length > maxBytes, binary: false };
}

// ---- @-mentions & attachments -------------------------------------------------------------------

const MAX_LISTED_FILES = 30_000;
const fileListCache = new Map<string, { at: number; files: string[] }>();

/** Project files for @-mention search: tracked + untracked-not-ignored, or a bounded walk outside git. */
export async function listFiles(cwd: string): Promise<string[]> {
  const hit = fileListCache.get(cwd);
  if (hit && Date.now() - hit.at < 10_000) return hit.files;
  const r = await git(cwd, ['ls-files', '-co', '--exclude-standard', '-z']);
  let files: string[];
  if (r.code === 0) {
    files = r.stdout.split('\0').filter(Boolean).slice(0, MAX_LISTED_FILES);
  } else {
    files = [];
    const walk = (rel: string, depth: number) => {
      if (depth > 8 || files.length >= MAX_LISTED_FILES) return;
      let entries;
      try {
        entries = readdirSync(join(cwd, rel), { withFileTypes: true });
      } catch {
        return;
      }
      for (const e of entries) {
        if (TREE_IGNORE.has(e.name) || e.name.startsWith('.')) continue;
        const p = rel ? `${rel}/${e.name}` : e.name;
        if (e.isDirectory()) walk(p, depth + 1);
        else if (e.isFile()) files.push(p);
      }
    };
    walk('', 0);
  }
  fileListCache.set(cwd, { at: Date.now(), files });
  return files;
}

/** Folders implied by a file list (for mentioning a whole directory). */
function dirsOf(files: string[]): string[] {
  const dirs = new Set<string>();
  for (const f of files) {
    const parts = f.split('/');
    for (let i = 1; i < parts.length; i++) dirs.add(parts.slice(0, i).join('/') + '/');
  }
  return [...dirs];
}

function isSubsequence(q: string, s: string): boolean {
  let i = 0;
  for (const ch of s) if (ch === q[i]) i++;
  return i === q.length;
}

/** Ranks paths for an @-mention query: name match beats path match beats fuzzy. */
export function rankPaths(paths: string[], query: string, limit = 30): string[] {
  const q = query.trim().toLowerCase();
  if (!q) return [...paths].sort((a, b) => a.split('/').length - b.split('/').length || a.length - b.length).slice(0, limit);
  const scored: Array<[number, string]> = [];
  for (const p of paths) {
    const lp = p.toLowerCase();
    const base = lp.replace(/\/$/, '').split('/').pop()!;
    const score = base === q ? 0 : base.startsWith(q) ? 1 : base.includes(q) ? 2 : lp.includes(q) ? 3 : isSubsequence(q, lp) ? 4 : -1;
    if (score >= 0) scored.push([score, p]);
  }
  return scored
    .sort((a, b) => a[0] - b[0] || a[1].length - b[1].length || a[1].localeCompare(b[1]))
    .slice(0, limit)
    .map(([, p]) => p);
}

export async function searchFiles(cwd: string, query: string, limit = 30): Promise<Array<{ path: string; dir: boolean }>> {
  const files = await listFiles(cwd);
  const all = [...files, ...dirsOf(files)];
  return rankPaths(all, query, limit).map((p) => ({ path: p.replace(/\/$/, ''), dir: p.endsWith('/') }));
}

export interface Attachment {
  path: string;
  /** 1-based inclusive line range (a selection in VS Code). */
  startLine?: number;
  endLine?: number;
}

const MAX_ATTACH_BYTES = 256 * 1024;

/** File (or folder listing) contents to hand Claude with a prompt. Paths are validated against the project. */
export function readAttachment(cwd: string, a: Attachment): { path: string; lines?: string; body: string } {
  const rel = safeRel(cwd, a.path);
  const abs = join(cwd, rel);
  if (!existsSync(abs)) throw new RpcError('NOT_FOUND', `No such file: ${rel}`);
  if (statSync(abs).isDirectory()) {
    const names = listDir(cwd, rel).map((e) => (e.dir ? `${e.name}/` : e.name));
    return { path: `${rel}/`, body: names.join('\n') };
  }
  const t = readText(cwd, rel, MAX_ATTACH_BYTES);
  if (t.binary) return { path: rel, body: '(binary file, contents not included)' };
  let body = t.content;
  let lines: string | undefined;
  if (a.startLine && a.startLine > 0) {
    const all = body.split('\n');
    const end = Math.min(Math.max(a.endLine ?? a.startLine, a.startLine), all.length);
    body = all.slice(a.startLine - 1, end).join('\n');
    lines = `${a.startLine}-${end}`;
  }
  if (t.truncated && !lines) body += '\n… (truncated)';
  return { path: rel, lines, body };
}
