import { spawn } from 'node-pty';
import { describe, expect, it } from 'vitest';
import { existsSync, mkdtempSync, readdirSync, readFileSync, realpathSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

// Isolate ~/.rift before importing anything that reads it.
process.env.RIFT_HOME = mkdtempSync(join(tmpdir(), 'rift-window-'));
const { Actions } = await import('../src/actions.js');
const { ScreenLines, windowCommand } = await import('../src/windowRun.js');
const { EventBus } = await import('../src/events.js');
const { NullNotifier } = await import('../src/notify.js');
const { openDb } = await import('../src/db.js');

/** What Terminal does, without a window. SHELL is the prompt the window would stay at. */
const terminal = (file: string, env: NodeJS.ProcessEnv, extra: object = {}) => spawn(file, [], { env: { ...env, TERM: 'dumb', TERM_PROGRAM: '', SHELL: '/usr/bin/true', ...extra } as Record<string, string> });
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
    const { actions, dir } = setup(async (file, env) => {
      pids.push(terminal(file, env).pid);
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

  it.skipIf(process.platform !== 'darwin')('shows the output as it comes, and gives the script a real terminal', async () => {
    const { actions } = setup(async (file, env) => {
      terminal(file, env);
    });
    const go = (script: string) => {
      const a = actions.save({ name: 'Job', kind: 'script', script, window: true });
      actions.run(a.id);
      return a.id;
    };
    const lines = (id: string) => actions.output(id).lines;
    const slow = go("[ -t 1 ] && echo 'tty é'; echo 'osascript is not allowed to send keystrokes. (1002)' >&2; sleep 30");
    await expect.poll(() => lines(slow).length, { timeout: 8000 }).toBeGreaterThanOrEqual(2);
    expect(lines(slow).join('\n')).toContain('tty é\nosascript is not');
    // The permission is Terminal's here.
    expect(actions.get(slow).run).toMatchObject({ state: 'running', window: true, warning: expect.stringContaining('Turn on Terminal') });
    await actions.stop(slow);
    expect(lines(slow).join('\n')).not.toContain('terminated');

    // More than the copy may hold, so it is emptied on the way; nothing is lost at the end.
    const many = go("i=0; while (( i++ < 60 )); do printf 'x%.0s' {1..40000}; echo; sleep 0.03; done; printf last");
    expect(await actions.settled(many, 15_000)).toMatchObject({ state: 'done' });
    expect(lines(many)).toHaveLength(61);
    expect(lines(many).at(-1)).toBe('last');

    // What it leaves running goes on.
    const left = go('sleep 8 & echo pid $!');
    expect(await actions.settled(left, 8000)).toMatchObject({ state: 'done' });
    const pid = Number(/pid (\d+)/.exec(lines(left).join(' '))![1]);
    await new Promise((r) => setTimeout(r, 300));
    expect(() => process.kill(pid, 0)).not.toThrow();
    process.kill(pid);
  }, 40_000);

  it('reads lines as they look on the screen', () => {
    const got: string[] = [];
    const s = new ScreenLines((l) => got.push(l));
    for (const c of ['one\r', '\n10%\r50%\r100%\r\n', '\x1b[31mred\x1b[0m\r\n\r\n', 'yess\b \b\r\nName', '? ']) s.push(c);
    expect(got).toEqual(['one', '100%', 'red', '', 'yes']);
    expect(s.partial).toBe('Name? ');
    s.end();
    expect(got.at(-1)).toBe('Name? ');
  });

  it.skipIf(process.platform !== 'darwin')('shows a question, takes the answer, and knows a hidden one', async () => {
    const { actions } = setup(async (file, env) => void terminal(file, env));
    const a = actions.save({ name: 'Job', kind: 'script', script: "printf 'Name? '; read n; echo \"hi $n\"; printf 'Password: '; read -s p; echo; echo \"${#p} long\"; sleep 30", window: true });
    actions.run(a.id);
    const out = () => actions.output(a.id);
    await expect.poll(() => out().partial, { timeout: 8000 }).toBe('Name? ');
    await expect.poll(() => actions.get(a.id).run!.waiting, { timeout: 3000 }).toBe(true);
    expect(actions.get(a.id).run!.input).toBe(true);
    expect(out().hidden).toBeUndefined();
    actions.input(a.id, 'Zoé\r');
    await expect.poll(() => [out().partial, out().hidden], { timeout: 5000 }).toEqual(['Password: ', true]);
    await expect.poll(() => actions.get(a.id).run!.waiting, { timeout: 3000 }).toBe(true);
    expect(out().lines).toEqual(['Name? Zoé', 'hi Zoé']);
    actions.input(a.id, 'hunter2\r');
    await expect.poll(() => out().lines.at(-1), { timeout: 5000 }).toBe('7 long');
    expect(JSON.stringify(out())).not.toContain('hunter2');
    await expect.poll(() => out().hidden, { timeout: 5000 }).toBeUndefined();
    // Busy again, however long it stays quiet.
    await new Promise((r) => setTimeout(r, 800));
    expect(actions.get(a.id).run!.waiting).toBeUndefined();
    // Ctrl-C, like in the window.
    actions.input(a.id, '\x03');
    expect(await actions.settled(a.id, 5000)).toMatchObject({ state: 'stopped' });
    expect(actions.get(a.id).run!.input).toBeUndefined();
    expect(() => actions.input(a.id, 'x')).toThrow(/can't take an answer/);
  }, 30_000);

  it.skipIf(process.platform !== 'darwin')('knows when a script waits for typing, whatever it printed', async () => {
    const { actions } = setup(async (file, env) => void terminal(file, env));
    const go = (script: string) => {
      const a = actions.save({ name: 'Job', kind: 'script', script, window: true });
      actions.run(a.id);
      return a.id;
    };
    const waiting = (id: string) => !!actions.get(id).run!.waiting;
    const said = (id: string) => [...actions.output(id).lines, actions.output(id).partial ?? ''].join('\n');
    // Not a question, but it reads. And what looks like one, but isn't.
    const asks = go("echo 'Enter it now.'; read x; echo \"got $x\"; sleep 30");
    const looks = go("printf 'Ready? '; sleep 30");
    const pipe = go("echo 'Reading?'; sleep 30 | cat");
    await expect.poll(() => waiting(asks), { timeout: 8000 }).toBe(true);
    await expect.poll(() => said(looks) + said(pipe), { timeout: 5000 }).toMatch(/Ready\?[^]*Reading\?/);
    await new Promise((r) => setTimeout(r, 1500));
    expect([waiting(looks), waiting(pipe)]).toEqual([false, false]);
    actions.input(asks, 'half');
    await new Promise((r) => setTimeout(r, 1000));
    expect(waiting(asks)).toBe(true);
    actions.input(asks, '\r');
    await expect.poll(() => said(asks), { timeout: 5000 }).toContain('got half');
    await expect.poll(() => waiting(asks), { timeout: 3000 }).toBe(false);
    await Promise.all([asks, looks, pipe].map((id) => actions.stop(id)));
  }, 30_000);

  it('reads what macOS says a process is doing', async () => {
    const native = '../native/tty-wait.mjs';
    const { foregroundLeaves, mainThreadCall } = await import(native);
    // A shell, its script, and one more in the background.
    expect(foregroundLeaves('10 1 10 20\n20 10 20 20\n21 20 20 20\n30 10 30 20\n')).toEqual([21]);
    const graph = (leaf: string) => `Call graph:\n    3 Thread_1   DispatchQueue_1: com.apple.main-thread  (serial)\n    + 3 start  (in dyld) + 1  [0x1]\n    +   ${leaf}  (in libsystem_kernel.dylib) + 8  [0x1]\n    3 Thread_2\n      3 read  (in libsystem_kernel.dylib) + 8  [0x1]\n\nTotal number`;
    expect(mainThreadCall(graph('3 read'))).toBe('read');
    expect(mainThreadCall(graph('3 __read_nocancel'))).toBe('read');
    expect(mainThreadCall(graph('3 kevent'))).toBe('events');
    expect(mainThreadCall(graph('3 __wait4'))).toBe('other');
    // Only some of the time: it is busy.
    expect(mainThreadCall(graph('1 read'))).toBe('other');
    expect(mainThreadCall('sample cannot examine process 1')).toBeUndefined();
  });

  it.skipIf(process.platform !== 'darwin')('Stop leaves a prompt in the window, or ends it when asked to close it', async () => {
    const work = mkdtempSync(join(tmpdir(), 'rift-close-'));
    const prompt = join(work, 'shell');
    writeFileSync(prompt, `#!/bin/sh\ntouch '${work}/prompt'\n`, { mode: 0o755 });
    let gone: Promise<void> | undefined;
    const { actions } = setup(async (file, env) => {
      const p = terminal(file, env, { SHELL: prompt });
      gone = new Promise((r) => p.onExit(() => r()));
    });
    const a = actions.save({ name: 'Job', kind: 'script', script: 'echo up; sleep 30', window: true });
    for (const close of [true, false]) {
      actions.run(a.id);
      await expect.poll(() => actions.output(a.id).lines.join(), { timeout: 8000 }).toContain('up');
      expect((await actions.stop(a.id, close)).run!.state).toBe('stopped');
      await gone;
      expect(existsSync(join(work, 'prompt'))).toBe(!close);
    }
  }, 30_000);

  it('opens a window unless the action says not to', async () => {
    let opened = 0;
    const { actions } = setup(async () => {
      opened++;
      throw new Error('No Terminal');
    });
    for (const [window, count] of [[undefined, 1], [false, 1], [true, 2]] as const) {
      const a = actions.save({ name: 'Job', kind: 'script', script: 'exit 0', window });
      actions.run(a.id);
      await actions.settled(a.id, 10_000);
      expect(opened).toBe(count);
    }
  });

  it('says so when the window does not open, and can go back to the background', async () => {
    const { actions } = setup(async () => {
      throw new Error('No Terminal');
    });
    const a = actions.save({ name: 'Job', kind: 'script', script: 'true', window: true });
    actions.run(a.id);
    expect(await actions.settled(a.id, 3000)).toMatchObject({ state: 'failed', error: 'No Terminal' });
    expect(actions.save({ id: a.id, window: false }).window).toBe(false);
  });

  it('opens by argv, with nothing variable inside a command', () => {
    expect(windowCommand('darwin', '/r/a b.command')).toEqual({ file: '/usr/bin/open', args: ['-b', 'com.apple.Terminal', '/r/a b.command'] });
    expect(windowCommand('win32', 'C:\\r\\x.ps1', 'pwsh.exe').args.join(' ')).not.toContain('x.ps1');
  });
});
