import { existsSync } from 'node:fs';
import { join } from 'node:path';
import { run, toolEnv } from './proc.js';
import { RpcError } from './rpcError.js';
import { TOOLS } from './proc.js';

/**
 * Branch, tag and history operations behind the Changes tab's graph. Every ref name and commit id
 * from the phone is validated before it reaches git, so none can be read as an option.
 */

const git = (cwd: string, args: string[], opts: { env?: NodeJS.ProcessEnv; input?: string } = {}) => run(TOOLS.git, ['-C', cwd, ...args], opts);

/** Never let an editor open: continuing a rebase/revert keeps the prepared message. */
const NO_EDITOR = ['-c', 'core.editor=true'];

async function ok(cwd: string, args: string[], opts: { env?: NodeJS.ProcessEnv; input?: string } = {}): Promise<string> {
  const r = await git(cwd, args, opts);
  if (r.code !== 0) throw new RpcError('GIT_FAILED', (r.stderr || r.stdout).trim() || `git ${args[0]} failed`);
  return r.stdout;
}

export type GitOp = 'merge' | 'rebase' | 'cherry-pick' | 'revert';

export interface RepoState {
  /** Checked-out branch; null when detached. */
  branch: string | null;
  head: string | null;
  upstream: string | null;
  ahead: number;
  behind: number;
  /** An operation stopped half-way (usually on conflicts). */
  op: GitOp | null;
  conflicts: string[];
  stashes: Array<{ index: number; message: string; ts: number }>;
}

async function gitDir(cwd: string): Promise<string> {
  return (await ok(cwd, ['rev-parse', '--absolute-git-dir'])).trim();
}

async function opInProgress(cwd: string): Promise<GitOp | null> {
  const d = await gitDir(cwd);
  if (existsSync(join(d, 'rebase-merge')) || existsSync(join(d, 'rebase-apply'))) return 'rebase';
  if (existsSync(join(d, 'MERGE_HEAD'))) return 'merge';
  if (existsSync(join(d, 'CHERRY_PICK_HEAD'))) return 'cherry-pick';
  if (existsSync(join(d, 'REVERT_HEAD'))) return 'revert';
  return null;
}

export async function state(cwd: string): Promise<RepoState> {
  const [branch, head, upstream, op, conflicts, stashes] = await Promise.all([
    git(cwd, ['symbolic-ref', '--short', '-q', 'HEAD']),
    git(cwd, ['rev-parse', '--verify', '-q', 'HEAD']),
    git(cwd, ['rev-parse', '--abbrev-ref', '--symbolic-full-name', '@{u}']),
    opInProgress(cwd),
    git(cwd, ['diff', '--name-only', '--diff-filter=U', '-z']),
    git(cwd, ['stash', 'list', '--format=%x1e%gd%x1f%ct%x1f%gs']),
  ]);
  let ahead = 0;
  let behind = 0;
  if (upstream.code === 0) {
    const c = await git(cwd, ['rev-list', '--left-right', '--count', '@{u}...HEAD']);
    const m = /^(\d+)\s+(\d+)/.exec(c.stdout.trim());
    if (m) [behind, ahead] = [Number(m[1]), Number(m[2])];
  }
  return {
    branch: branch.code === 0 ? branch.stdout.trim() : null,
    head: head.code === 0 ? head.stdout.trim() : null,
    upstream: upstream.code === 0 ? upstream.stdout.trim() : null,
    ahead,
    behind,
    op,
    conflicts: [...new Set(conflicts.stdout.split('\0').filter(Boolean))],
    stashes: stashes.stdout
      .split('\x1e')
      .map((r) => r.trim().split('\x1f'))
      .filter((f) => f.length === 3)
      .map(([ref, ts, message]) => ({ index: Number(/\{(\d+)\}/.exec(ref)?.[1] ?? 0), ts: Number(ts) * 1000, message })),
  };
}

// ---- validation ---------------------------------------------------------------------------------

/** A branch or tag name git would accept, that can't pass for an option. */
export async function assertRefName(cwd: string, name: unknown, kind: 'branch' | 'tag' = 'branch'): Promise<string> {
  if (typeof name !== 'string' || !name || name.startsWith('-') || /[\0-\x20\x7f~^:?*[\\]/.test(name)) throw new RpcError('BAD_REF', 'Not a valid name');
  const r = kind === 'branch' ? await git(cwd, ['check-ref-format', '--branch', name]) : await git(cwd, ['check-ref-format', `refs/tags/${name}`]);
  if (r.code !== 0) throw new RpcError('BAD_REF', `"${name}" is not a valid ${kind} name`);
  return name;
}

/** A revision (hash, branch, tag, `HEAD~2`) that can't pass for an option, to be verified by git. */
export function assertRev(ref: unknown): string {
  if (typeof ref !== 'string' || !ref || ref.length > 256 || ref.startsWith('-') || /[\0-\x20\x7f:]/.test(ref)) throw new RpcError('BAD_REF', 'Not a valid commit or branch');
  return ref;
}

/** A commit id or an existing ref name → full commit hash. */
export async function resolveCommit(cwd: string, ref: unknown): Promise<string> {
  const s = assertRev(ref);
  const r = await git(cwd, ['rev-parse', '--verify', '-q', '--end-of-options', `${s}^{commit}`]);
  if (r.code !== 0) throw new RpcError('NOT_FOUND', `No such commit: ${s}`);
  return r.stdout.trim();
}

async function localBranchExists(cwd: string, name: string): Promise<boolean> {
  return (await git(cwd, ['show-ref', '--verify', '-q', `refs/heads/${name}`])).code === 0;
}

async function assertIdle(cwd: string): Promise<void> {
  const op = await opInProgress(cwd);
  if (op) throw new RpcError('GIT_BUSY', `A ${op} is in progress. Continue or abort it first.`);
}

/** Result of operations that can stop on conflicts instead of failing. */
export interface OpResult {
  ok: boolean;
  conflicts: string[];
  message: string;
}

async function conflictAware(cwd: string, args: string[]): Promise<OpResult> {
  const r = await git(cwd, args);
  const message = (r.stdout + '\n' + r.stderr).trim();
  if (r.code === 0) return { ok: true, conflicts: [], message };
  const s = await state(cwd);
  if (s.op || s.conflicts.length) return { ok: false, conflicts: s.conflicts, message };
  throw new RpcError('GIT_FAILED', r.stderr.trim() || r.stdout.trim() || `git ${args[0]} failed`);
}

// ---- branches & tags ----------------------------------------------------------------------------

export interface BranchInfo {
  name: string;
  kind: 'branch' | 'remote';
  current: boolean;
  /** Last commit: time (ms since epoch) and subject. */
  ts: number;
  subject: string;
}

const MAX_BRANCHES = 500;

/** Local branches, then remote ones without a local branch of the same name, latest commit first. */
export async function branches(cwd: string): Promise<{ current: string | null; branches: BranchInfo[] }> {
  const format = '--format=%(refname)%1f%(symref)%1f%(committerdate:unix)%1f%(contents:subject)';
  const [head, refs] = await Promise.all([
    git(cwd, ['symbolic-ref', '--short', '-q', 'HEAD']),
    ok(cwd, ['for-each-ref', '--sort=-committerdate', format, 'refs/heads', 'refs/remotes']),
  ]);
  const current = head.code === 0 ? head.stdout.trim() : null;
  const local: BranchInfo[] = [];
  const remote: BranchInfo[] = [];
  for (const line of refs.split(/\r?\n/)) {
    const [ref, symref, ts, subject] = line.split('\x1f');
    if (!ref || symref) continue; // origin/HEAD only points at another branch
    const isLocal = ref.startsWith('refs/heads/');
    const name = ref.slice(isLocal ? 'refs/heads/'.length : 'refs/remotes/'.length);
    (isLocal ? local : remote).push({ name, kind: isLocal ? 'branch' : 'remote', current: isLocal && name === current, ts: Number(ts) * 1000, subject: subject ?? '' });
  }
  const names = new Set(local.map((b) => b.name));
  const remoteOnly = remote.filter((b) => !names.has(b.name.split('/').slice(1).join('/')));
  return { current, branches: [...local, ...remoteOnly].slice(0, MAX_BRANCHES) };
}

/** `git switch`; `DIRTY` when uncommitted changes are in the way (git then changes nothing). */
async function switchTo(cwd: string, args: string[]): Promise<void> {
  const r = await git(cwd, ['switch', ...args], { env: { ...toolEnv(), LC_ALL: 'C' } }); // the check below reads English
  if (r.code === 0) return;
  const message = (r.stderr || r.stdout).trim() || 'git switch failed';
  throw new RpcError(/would be overwritten by checkout/.test(message) ? 'DIRTY' : 'GIT_FAILED', message);
}

/** Checks out a local branch, a remote branch (as a tracking local branch) or a commit (detached). */
export async function checkout(cwd: string, ref: string, kind: 'branch' | 'remote' | 'commit'): Promise<{ branch: string | null }> {
  await assertIdle(cwd);
  if (kind === 'commit') {
    await switchTo(cwd, ['--detach', await resolveCommit(cwd, ref)]);
    return { branch: null };
  }
  const name = await assertRefName(cwd, ref);
  if (kind === 'remote') {
    const local = name.split('/').slice(1).join('/');
    if (local && (await localBranchExists(cwd, local))) {
      await switchTo(cwd, [local]);
      return { branch: local };
    }
    await switchTo(cwd, ['--track', name]);
    return { branch: local };
  }
  await switchTo(cwd, [name]);
  return { branch: name };
}

export async function createBranch(cwd: string, name: string, at: string, checkoutIt: boolean): Promise<void> {
  const n = await assertRefName(cwd, name);
  const sha = await resolveCommit(cwd, at);
  if (checkoutIt) {
    await assertIdle(cwd);
    await switchTo(cwd, ['-c', n, sha]);
  } else {
    await ok(cwd, ['branch', n, sha]);
  }
}

export async function renameBranch(cwd: string, from: string, to: string): Promise<void> {
  await ok(cwd, ['branch', '-m', await assertRefName(cwd, from), await assertRefName(cwd, to)]);
}

/** Deletes a local branch; `force` also deletes it when it isn't merged. */
export async function deleteBranch(cwd: string, name: string, force: boolean): Promise<void> {
  const n = await assertRefName(cwd, name);
  const r = await git(cwd, ['branch', force ? '-D' : '-d', n]);
  if (r.code === 0) return;
  if (/not fully merged/.test(r.stderr)) throw new RpcError('NOT_MERGED', `${n} has commits that aren't merged anywhere.`);
  throw new RpcError('GIT_FAILED', r.stderr.trim());
}

export async function createTag(cwd: string, name: string, at: string, message?: string): Promise<void> {
  const n = await assertRefName(cwd, name, 'tag');
  const sha = await resolveCommit(cwd, at);
  if (message?.trim()) await ok(cwd, ['tag', '-a', n, sha, '-F', '-'], { input: message.trim() + '\n' });
  else await ok(cwd, ['tag', n, sha]);
}

export async function deleteTag(cwd: string, name: string): Promise<void> {
  await ok(cwd, ['tag', '-d', await assertRefName(cwd, name, 'tag')]);
}

// ---- history-changing operations ----------------------------------------------------------------

export async function merge(cwd: string, ref: string): Promise<OpResult> {
  await assertIdle(cwd);
  // Merge by name when given one, so the commit message says "Merge branch 'x'".
  const target = assertRev(ref);
  await resolveCommit(cwd, target);
  return conflictAware(cwd, ['merge', '--no-edit', target]);
}

/** Rebases the checked-out branch onto `onto`. */
export async function rebase(cwd: string, onto: string): Promise<OpResult> {
  await assertIdle(cwd);
  return conflictAware(cwd, [...NO_EDITOR, 'rebase', await resolveCommit(cwd, onto)]);
}

export async function cherryPick(cwd: string, sha: string): Promise<OpResult> {
  await assertIdle(cwd);
  const c = await resolveCommit(cwd, sha);
  const merge = (await ok(cwd, ['rev-list', '--parents', '-n', '1', c])).trim().split(' ').length > 2;
  return conflictAware(cwd, ['cherry-pick', ...(merge ? ['-m', '1'] : []), c]);
}

/** A new commit that undoes `sha` (against its first parent for merges). */
export async function revert(cwd: string, sha: string): Promise<OpResult> {
  await assertIdle(cwd);
  const c = await resolveCommit(cwd, sha);
  const merge = (await ok(cwd, ['rev-list', '--parents', '-n', '1', c])).trim().split(' ').length > 2;
  return conflictAware(cwd, ['revert', '--no-edit', ...(merge ? ['-m', '1'] : []), c]);
}

/**
 * Moves the checked-out branch to `sha`. `hard` first stashes uncommitted changes (untracked too),
 * so nothing is lost; the stash is reported back.
 */
export async function reset(cwd: string, sha: string, mode: 'soft' | 'mixed' | 'hard'): Promise<{ previous: string; stashed: boolean }> {
  if (!['soft', 'mixed', 'hard'].includes(mode)) throw new RpcError('BAD_MODE', 'Mode must be soft, mixed or hard');
  await assertIdle(cwd);
  const target = await resolveCommit(cwd, sha);
  const previous = (await ok(cwd, ['rev-parse', 'HEAD'])).trim();
  let stashed = false;
  if (mode === 'hard') {
    const dirty = (await ok(cwd, ['status', '--porcelain'])).trim() !== '';
    if (dirty) {
      await ok(cwd, ['stash', 'push', '--include-untracked', '-m', `Rift: before reset to ${target.slice(0, 7)}`]);
      stashed = true;
    }
  }
  await ok(cwd, ['reset', `--${mode}`, target]);
  return { previous, stashed };
}

/**
 * Changes a commit's message. The commit and every later one on the checked-out branch are
 * recreated with the same trees and authors (`commit-tree`), so the working tree and index stay as
 * they are. Refused across merges, and for commits already on a remote unless `force`.
 */
export async function reword(cwd: string, sha: string, message: string, force = false): Promise<{ sha: string; rewritten: number }> {
  if (typeof message !== 'string' || !message.trim()) throw new RpcError('BAD_MESSAGE', 'Commit message is empty');
  await assertIdle(cwd);
  const target = await resolveCommit(cwd, sha);
  const head = (await ok(cwd, ['rev-parse', 'HEAD'])).trim();
  if ((await git(cwd, ['merge-base', '--is-ancestor', target, head])).code !== 0) {
    throw new RpcError('NOT_ON_BRANCH', 'Only commits on the checked-out branch can be renamed. Check out its branch first.');
  }
  const later = (await ok(cwd, ['rev-list', '--reverse', '--ancestry-path', `${target}..${head}`])).split('\n').filter(Boolean);
  if ((await ok(cwd, ['rev-list', '--merges', `${target}..${head}`])).trim()) {
    throw new RpcError('HAS_MERGES', 'A merge comes after this commit, so it can\'t be renamed here.');
  }
  if (!force) {
    const remotes = (await ok(cwd, ['branch', '-r', '--contains', target, '--format=%(refname:short)'])).split('\n').filter(Boolean);
    if (remotes.length) throw new RpcError('PUSHED', `This commit is already on ${remotes[0]}. Renaming it means force-pushing afterwards.`, { remotes });
  }
  const map = new Map<string, string>();
  for (const old of [target, ...later]) {
    const [tree, parents, name, email, date] = (await ok(cwd, ['log', '-1', '--date=raw', '--format=%T%x1f%P%x1f%an%x1f%ae%x1f%ad', old])).trim().split('\x1f');
    const body = old === target ? message.trim() + '\n' : await ok(cwd, ['log', '-1', '--format=%B', old]);
    const env = { ...toolEnv(), GIT_AUTHOR_NAME: name, GIT_AUTHOR_EMAIL: email, GIT_AUTHOR_DATE: date };
    const ps = parents.split(' ').filter(Boolean).flatMap((p) => ['-p', map.get(p) ?? p]);
    map.set(old, (await ok(cwd, ['commit-tree', tree, ...ps, '-F', '-'], { env, input: body })).trim());
  }
  const newHead = map.get(head)!;
  const ref = await git(cwd, ['symbolic-ref', '-q', 'HEAD']);
  if (ref.code === 0) await ok(cwd, ['update-ref', '-m', 'rift: reword', ref.stdout.trim(), newHead, head]);
  else await ok(cwd, ['update-ref', '--no-deref', '-m', 'rift: reword', 'HEAD', newHead, head]);
  return { sha: map.get(target)!, rewritten: later.length + 1 };
}

/** Stages everything and continues the stopped merge/rebase/cherry-pick/revert. */
export async function continueOp(cwd: string): Promise<OpResult> {
  const op = await opInProgress(cwd);
  if (!op) throw new RpcError('NO_OP', 'Nothing to continue');
  await ok(cwd, ['add', '-A']);
  const check = await git(cwd, ['diff', '--cached', '--check']);
  if (/conflict marker/.test(check.stdout)) {
    const files = [...new Set([...check.stdout.matchAll(/^([^\n:]+):\d+: leftover conflict marker/gm)].map((m) => m[1]))];
    throw new RpcError('UNRESOLVED', `Conflict markers are still in ${files.join(', ') || 'some files'}.`, { files });
  }
  if (op === 'merge') return conflictAware(cwd, ['commit', '--no-edit']);
  return conflictAware(cwd, [...NO_EDITOR, op, '--continue']);
}

export async function abortOp(cwd: string): Promise<void> {
  const op = await opInProgress(cwd);
  if (!op) throw new RpcError('NO_OP', 'Nothing to abort');
  await ok(cwd, [op, '--abort']);
}

// ---- remotes & stash ----------------------------------------------------------------------------

export async function fetch(cwd: string): Promise<string> {
  const r = await git(cwd, ['fetch', '--all', '--prune']);
  if (r.code !== 0) throw new RpcError('FETCH_FAILED', (r.stderr || r.stdout).trim());
  return (r.stderr || r.stdout).trim();
}

export async function pull(cwd: string): Promise<OpResult> {
  await assertIdle(cwd);
  return conflictAware(cwd, ['pull', '--no-edit']);
}

export async function stash(cwd: string, message?: string): Promise<void> {
  const args = ['stash', 'push', '--include-untracked'];
  if (message?.trim()) args.push('-m', message.trim());
  const out = await ok(cwd, args);
  if (/No local changes/.test(out)) throw new RpcError('NOTHING', 'No changes to stash');
}

const stashRef = (index: unknown) => {
  if (!Number.isInteger(index) || (index as number) < 0) throw new RpcError('BAD_REF', 'Bad stash');
  return `stash@{${index}}`;
};

export async function stashApply(cwd: string, index: number, pop: boolean): Promise<OpResult> {
  return conflictAware(cwd, ['stash', pop ? 'pop' : 'apply', stashRef(index)]);
}

export async function stashDrop(cwd: string, index: number): Promise<void> {
  await ok(cwd, ['stash', 'drop', stashRef(index)]);
}
