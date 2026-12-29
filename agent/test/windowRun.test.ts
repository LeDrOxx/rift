import { spawn } from 'node:child_process';
import { describe, expect, it } from 'vitest';
import { existsSync, mkdtempSync, readdirSync, readFileSync, realpathSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

// Isolate ~/.rift before importing anything that reads it.
process.env.RIFT_HOME = mkdtempSync(join(tmpdir(), 'rift-window-'));
const { Actions } = await import('../src/actions.js');
const { windowCommand } = await import('../src/windowRun.js');
const { EventBus } = await import('../src/events.js');
const { NullNotifier } = await import('../src/notify.js');
const { openDb } = await import('../src/db.js');

type Open = (file: string, env: NodeJS.ProcessEnv) => Promise<void>;
function setup(openWindow: Open) {
  const db = openDb(':memory:');
  const dir = mkdtempSync(join(tmpdir(), 'rift-act-'));
  return { dir, actions: new Actions({ db, bus: new EventBus(db), notifier: new NullNotifier(), resolveCwd: (c) => c, dir, openWindow }) };
}
const until = async (f: () => boolean) => {
  for (let i = 0; i < 100 && !f(); i++) await new Promise((r) => setTimeout(r, 50));
};

describe('scripts in a terminal window', () => {
  it.skipIf(process.platform !== 'darwin')('reports how the script ended; Stop, a closed window and the time limit end it', async () => {
    const pids: number[] = [];
    // What Terminal does, without a window: runs the file in a process group of its own. SHELL is
    // the prompt the window would stay at.
    const { actions, dir } = setup(async (file, env) => {
      pids.push(spawn(file, [], { env: { ...env, TERM: 'dumb', SHELL: '/usr/bin/true' }, detached: true, stdio: 'ignore' }).pid!);
    });
    const work = realpathSync(mkdtempSync(join(tmpdir(), "rift $(x) 'q ")));
    const at = (f: string) => join(work, f);
    const go = (script: string, extra: object = {}) => {
      const a = actions.save({ name: 'Job', kind: 'script', script, window: true, cwd: work, ...extra });
      expect(a.window).toBe(true);
      actions.run(a.id);
      return a.id;
    };
    expect(await actions.settled(go('pwd > where'), 8000)).toMatchObject({ state: 'done', exitCode: 0 });
    expect(readFileSync(at('where'), 'utf8')).toBe(`${work}\n`);
    expect(await actions.settled(go('exit 3'), 8000)).toMatchObject({ state: 'failed', exitCode: 3, error: 'Exited with code 3' });

    // Stop ends the script, not the window around it (which reports the code).
    const slow = go('touch slow; exec sleep 30');
    await until(() => existsSync(at('slow')));
    expect((await actions.stop(slow)).run).toMatchObject({ state: 'stopped', exitCode: 143 });

    const closed = go('touch closed; sleep 30');
    await until(() => existsSync(at('closed')));
    process.kill(-pids.at(-1)!, 'SIGKILL');
    expect(await actions.settled(closed, 8000)).toMatchObject({ state: 'stopped' });

    expect(await actions.settled(go('sleep 30', { timeoutSec: 5 }), 12_000)).toMatchObject({ state: 'failed', error: 'Stopped after 5 seconds (its time limit)' });
    expect(readdirSync(join(dir, 'actions')).filter((d) => d.startsWith('window-'))).toEqual([]);
  }, 40_000);

  it('says so when the window does not open, and can go back to the background', async () => {
    const { actions } = setup(async () => {
      throw new Error('No Terminal');
    });
    const a = actions.save({ name: 'Job', kind: 'script', script: 'true', window: true });
    actions.run(a.id);
    expect(await actions.settled(a.id, 3000)).toMatchObject({ state: 'failed', error: 'No Terminal' });
    expect(actions.save({ id: a.id, window: false }).window).toBeUndefined();
  });

  it('opens by argv, with nothing variable inside a command', () => {
    expect(windowCommand('darwin', '/r/a b.command')).toEqual({ file: '/usr/bin/open', args: ['-b', 'com.apple.Terminal', '/r/a b.command'] });
    expect(windowCommand('win32', 'C:\\r\\x.ps1', 'pwsh.exe').args.join(' ')).not.toContain('x.ps1');
  });
});
