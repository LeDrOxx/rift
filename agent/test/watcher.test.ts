import { afterEach, describe, expect, it } from 'vitest';
import { execFileSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, realpathSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import * as git from '../src/git.js';
import { gitPathKind, ProjectWatcher } from '../src/watcher.js';

const sh = (cwd: string, ...args: string[]) =>
  execFileSync('git', ['-C', cwd, '-c', 'user.name=t', '-c', 'user.email=t@t', '-c', 'commit.gpgsign=false', ...args], { encoding: 'utf8' });
const wait = (ms: number) => new Promise((r) => setTimeout(r, ms));

function repo(): string {
  const d = realpathSync(mkdtempSync(join(tmpdir(), 'rift-watch-')));
  sh(d, 'init', '-q', '-b', 'main');
  mkdirSync(join(d, 'pkg'));
  writeFileSync(join(d, 'pkg', 'a.txt'), 'one\n');
  sh(d, 'add', '-A');
  sh(d, 'commit', '-q', '-m', 'one');
  return d;
}

let w: ProjectWatcher | undefined;
afterEach(() => w?.stop());

/** Watches `dir` the way the server does (reads the status on each change), once start-up events settled. */
async function watching(dir: string): Promise<boolean[]> {
  const calls: boolean[] = [];
  w = new ProjectWatcher(dir, async (refs) => {
    calls.push(refs);
    await git.status(dir);
  }, { gitDirs: await git.externalGitDirs(dir), debounceMs: 100 });
  w.start();
  await wait(700);
  calls.length = 0;
  return calls;
}

describe('project watcher', () => {
  it('tells history from staging and ignores the rest of .git', () => {
    for (const f of ['HEAD', 'packed-refs', 'refs/heads/main', 'refs/remotes/origin/main', 'MERGE_HEAD']) expect(gitPathKind(f)).toBe('refs');
    expect(gitPathKind('index')).toBe('index');
    for (const f of ['', 'index.lock', 'refs/heads/main.lock', 'objects/ab/cd', 'logs/HEAD', 'COMMIT_EDITMSG', 'worktrees/x/HEAD']) expect(gitPathKind(f)).toBeNull();
  });

  it('sees commits in a repository, a subfolder of one and a worktree', async () => {
    const d = repo();
    const tree = `${d}-tree`;
    sh(d, 'worktree', 'add', '-q', '-b', 'side', tree);
    for (const dir of [d, join(d, 'pkg'), tree]) {
      const calls = await watching(dir);
      sh(dir, 'commit', '-q', '--allow-empty', '-m', 'next');
      await wait(900);
      expect(calls, dir).toContain(true);
      w!.stop();
    }
  });

  it('does not set itself off by reading the status', async () => {
    const d = repo();
    const calls = await watching(d);
    writeFileSync(join(d, 'pkg', 'a.txt'), 'one\n'); // same content: git may refresh its index
    await wait(1500);
    expect(calls.length).toBeGreaterThan(0);
    expect(calls.length).toBeLessThanOrEqual(3);
  });

  it('still reports while something keeps writing', async () => {
    const d = repo();
    const calls = await watching(d);
    const t = setInterval(() => writeFileSync(join(d, 'dev.log'), String(Date.now())), 30);
    await wait(3000);
    clearInterval(t);
    expect(calls.length).toBeGreaterThan(0);
  });
});
