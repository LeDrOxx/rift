import { describe, expect, it } from 'vitest';
import { mkdtempSync, readFileSync, realpathSync, writeFileSync, existsSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { execFileSync } from 'node:child_process';
import * as git from '../src/git.js';
import * as ops from '../src/gitOps.js';

const tmp = () => realpathSync(mkdtempSync(join(tmpdir(), 'rift-gitops-')));
const sh = (cwd: string, ...args: string[]) => execFileSync('git', ['-C', cwd, ...args], { encoding: 'utf8' }).trim();

function repo(): string {
  const d = tmp();
  sh(d, 'init', '-q', '-b', 'main');
  sh(d, 'config', 'user.email', 't@t');
  sh(d, 'config', 'user.name', 't');
  sh(d, 'config', 'commit.gpgsign', 'false');
  for (const [f, m] of [['a.txt', 'one'], ['b.txt', 'two'], ['c.txt', 'three']]) {
    writeFileSync(join(d, f), `${m}\n`);
    sh(d, 'add', '-A');
    sh(d, 'commit', '-q', '-m', m);
  }
  return d;
}
const subjects = (d: string) => sh(d, 'log', '--format=%s').split('\n');

describe('git graph operations', () => {
  it('refuses names and ids that could pass for options', async () => {
    const d = repo();
    for (const bad of ['-D', '--upload-pack=x', 'a b', 'x..y', 'x~1', '']) {
      await expect(ops.createBranch(d, bad, 'HEAD', false)).rejects.toMatchObject({ code: 'BAD_REF' });
    }
    await expect(ops.checkout(d, '--orphan', 'branch')).rejects.toMatchObject({ code: 'BAD_REF' });
    await expect(ops.reset(d, '--hard', 'mixed')).rejects.toMatchObject({ code: 'BAD_REF' });
    await expect(ops.reset(d, 'HEAD', 'keep' as never)).rejects.toMatchObject({ code: 'BAD_MODE' });
    await expect(ops.stashDrop(d, -1)).rejects.toMatchObject({ code: 'BAD_REF' });
  });

  it('creates, checks out, renames and deletes branches and tags', async () => {
    const d = repo();
    const first = sh(d, 'rev-list', '--max-parents=0', 'HEAD');
    await ops.createBranch(d, 'feature/x', first, true);
    expect((await ops.state(d)).branch).toBe('feature/x');
    await ops.renameBranch(d, 'feature/x', 'feature/y');
    await ops.checkout(d, 'main', 'branch');
    await expect(ops.deleteBranch(d, 'nope', false)).rejects.toMatchObject({ code: 'GIT_FAILED' });
    writeFileSync(join(d, 'only-y.txt'), 'y\n');
    await ops.checkout(d, 'feature/y', 'branch');
    sh(d, 'add', '-A');
    sh(d, 'commit', '-q', '-m', 'only on y');
    await ops.checkout(d, 'main', 'branch');
    await expect(ops.deleteBranch(d, 'feature/y', false)).rejects.toMatchObject({ code: 'NOT_MERGED' });
    await ops.deleteBranch(d, 'feature/y', true);
    await ops.checkout(d, first, 'commit');
    expect((await ops.state(d)).branch).toBeNull();
    await ops.checkout(d, 'main', 'branch');

    await ops.createTag(d, 'v1', 'HEAD');
    await ops.createTag(d, 'v1.1', 'HEAD', 'Release notes');
    expect(sh(d, 'cat-file', '-t', 'v1.1')).toBe('tag');
    await ops.deleteTag(d, 'v1');
    expect(sh(d, 'tag')).toBe('v1.1');
  });

  it('lists branches, hiding remote ones that have a local branch', async () => {
    const d = repo();
    const remote = tmp();
    sh(remote, 'init', '-q', '--bare');
    sh(d, 'remote', 'add', 'origin', remote);
    sh(d, 'branch', 'feat/away');
    sh(d, 'push', '-q', 'origin', 'main', 'feat/away');
    sh(d, 'remote', 'set-head', 'origin', 'main');
    sh(d, 'branch', '-D', 'feat/away');
    sh(d, 'branch', 'side');
    const r = await ops.branches(d);
    expect(r.current).toBe('main');
    expect(r.branches.map((b) => [b.name, b.kind, b.current]).sort()).toEqual([['main', 'branch', true], ['origin/feat/away', 'remote', false], ['side', 'branch', false]]);
    expect(r.branches[0]).toMatchObject({ subject: 'three' });
    expect(r.branches[0].ts).toBeGreaterThan(0);

    expect(await ops.checkout(d, 'origin/feat/away', 'remote')).toEqual({ branch: 'feat/away' });
    expect((await ops.branches(d)).branches.some((b) => b.kind === 'remote')).toBe(false);

    const empty = tmp();
    sh(empty, 'init', '-q', '-b', 'main');
    expect(await ops.branches(empty)).toEqual({ current: 'main', branches: [] });
  });

  it('says when uncommitted changes block a checkout, and keeps them', async () => {
    const d = repo();
    sh(d, 'branch', 'old', 'HEAD~1'); // without c.txt
    writeFileSync(join(d, 'c.txt'), 'edited\n');
    await expect(ops.checkout(d, 'old', 'branch')).rejects.toMatchObject({ code: 'DIRTY' });
    expect(readFileSync(join(d, 'c.txt'), 'utf8')).toBe('edited\n');
    await ops.createBranch(d, 'fresh', 'HEAD', true); // from here they come along
    expect((await ops.state(d)).branch).toBe('fresh');
    expect(readFileSync(join(d, 'c.txt'), 'utf8')).toBe('edited\n');
  });

  it('renames an older commit without touching the tree, and guards pushed commits', async () => {
    const d = repo();
    writeFileSync(join(d, 'dirty.txt'), 'uncommitted\n');
    const middle = sh(d, 'rev-parse', 'HEAD~1');
    const tree = sh(d, 'rev-parse', 'HEAD^{tree}');
    const r = await ops.reword(d, middle, 'two, renamed\n\nwith a body');
    expect(r.rewritten).toBe(2);
    expect(subjects(d)).toEqual(['three', 'two, renamed', 'one']);
    expect(sh(d, 'log', '-1', '--format=%B', 'HEAD~1')).toBe('two, renamed\n\nwith a body');
    expect(sh(d, 'rev-parse', 'HEAD^{tree}')).toBe(tree);
    expect(readFileSync(join(d, 'dirty.txt'), 'utf8')).toBe('uncommitted\n'); // working tree untouched
    expect((await git.commitFiles(d, r.sha)).message).toBe('two, renamed\n\nwith a body');

    // pushed: refused unless forced; then force-with-lease push works
    const remote = tmp();
    sh(remote, 'init', '-q', '--bare');
    sh(d, 'remote', 'add', 'origin', remote);
    sh(d, 'push', '-q', '-u', 'origin', 'main');
    await expect(ops.reword(d, 'HEAD', 'three again')).rejects.toMatchObject({ code: 'PUSHED' });
    await ops.reword(d, 'HEAD', 'three again', true);
    await expect(git.push(d)).rejects.toMatchObject({ code: 'PUSH_REJECTED' });
    await git.push(d, true);
    expect(sh(remote, 'log', '-1', '--format=%s', 'main')).toBe('three again');

    // not on the checked-out branch
    sh(d, 'switch', '-q', '-c', 'side', 'HEAD~2');
    await expect(ops.reword(d, 'main', 'x')).rejects.toMatchObject({ code: 'NOT_ON_BRANCH' });
  });

  it('reverts, cherry-picks and resets (stashing before a hard reset)', async () => {
    const d = repo();
    await ops.revert(d, 'HEAD');
    expect(existsSync(join(d, 'c.txt'))).toBe(false);
    expect(subjects(d)[0]).toMatch(/^Revert "three"/);

    sh(d, 'switch', '-q', '-c', 'side', 'HEAD~3');
    writeFileSync(join(d, 'side.txt'), 's\n');
    sh(d, 'add', '-A');
    sh(d, 'commit', '-q', '-m', 'side work');
    const side = sh(d, 'rev-parse', 'HEAD');
    sh(d, 'switch', '-q', 'main');
    expect((await ops.cherryPick(d, side)).ok).toBe(true);
    expect(subjects(d)[0]).toBe('side work');

    writeFileSync(join(d, 'wip.txt'), 'wip\n');
    const r = await ops.reset(d, 'HEAD~2', 'hard');
    expect(r.stashed).toBe(true);
    expect(existsSync(join(d, 'wip.txt'))).toBe(false);
    const st = await ops.state(d);
    expect(st.stashes[0].message).toContain('Rift: before reset');
    expect((await ops.stashApply(d, 0, true)).ok).toBe(true);
    expect(existsSync(join(d, 'wip.txt'))).toBe(true);
    expect((await ops.state(d)).stashes).toEqual([]);

    await ops.reset(d, r.previous, 'soft'); // undo
    expect(subjects(d)[0]).toBe('side work');
  });

  it('stops a merge on conflicts, then continues once resolved or aborts', async () => {
    const d = repo();
    sh(d, 'switch', '-q', '-c', 'other', 'HEAD~1');
    writeFileSync(join(d, 'c.txt'), 'other side\n');
    sh(d, 'add', '-A');
    sh(d, 'commit', '-q', '-m', 'other c');
    sh(d, 'switch', '-q', 'main');

    let r = await ops.merge(d, 'other');
    expect(r).toMatchObject({ ok: false, conflicts: ['c.txt'] });
    expect((await ops.state(d)).op).toBe('merge');
    await expect(ops.checkout(d, 'other', 'branch')).rejects.toMatchObject({ code: 'GIT_BUSY' });
    await expect(ops.continueOp(d)).rejects.toMatchObject({ code: 'UNRESOLVED' });
    await ops.abortOp(d);
    expect((await ops.state(d)).op).toBeNull();

    r = await ops.merge(d, 'other');
    writeFileSync(join(d, 'c.txt'), 'resolved\n');
    r = await ops.continueOp(d);
    expect(r.ok).toBe(true);
    expect(sh(d, 'rev-list', '--parents', '-n', '1', 'HEAD').split(' ')).toHaveLength(3);

    // rebase with a conflict, then resolve and continue (no editor opens)
    sh(d, 'switch', '-q', '-c', 'topic', 'HEAD~2');
    writeFileSync(join(d, 'c.txt'), 'topic side\n');
    sh(d, 'add', '-A');
    sh(d, 'commit', '-q', '-m', 'topic c');
    r = await ops.rebase(d, 'main');
    expect(r.ok).toBe(false);
    expect((await ops.state(d)).op).toBe('rebase');
    writeFileSync(join(d, 'c.txt'), 'both\n');
    expect((await ops.continueOp(d)).ok).toBe(true);
    expect(subjects(d)[0]).toBe('topic c');
    expect((await ops.state(d)).op).toBeNull();
  });

  it('stashes and drops; reports upstream ahead/behind', async () => {
    const d = repo();
    await expect(ops.stash(d)).rejects.toMatchObject({ code: 'NOTHING' });
    writeFileSync(join(d, 'n.txt'), 'n\n');
    await ops.stash(d, 'my stash');
    expect((await ops.state(d)).stashes[0]).toMatchObject({ index: 0, message: expect.stringContaining('my stash') });
    await ops.stashDrop(d, 0);
    expect((await ops.state(d)).stashes).toEqual([]);

    const remote = tmp();
    sh(remote, 'init', '-q', '--bare');
    sh(d, 'remote', 'add', 'origin', remote);
    sh(d, 'push', '-q', '-u', 'origin', 'main');
    sh(d, 'commit', '-q', '--allow-empty', '-m', 'local only');
    expect(await ops.state(d)).toMatchObject({ branch: 'main', upstream: 'origin/main', ahead: 1, behind: 0 });
    await ops.reset(d, 'HEAD~2', 'hard');
    expect(await ops.state(d)).toMatchObject({ ahead: 0, behind: 1 });
    expect((await ops.pull(d)).ok).toBe(true);
    expect(await ops.state(d)).toMatchObject({ ahead: 0, behind: 0 });
    await ops.checkout(d, 'origin/main', 'remote'); // existing local branch: just switches
    expect((await ops.state(d)).branch).toBe('main');
  });
});
