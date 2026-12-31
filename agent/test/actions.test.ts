import { afterAll, beforeAll, describe, expect, it } from 'vitest';
import { existsSync, mkdtempSync, readFileSync, realpathSync, statSync, writeFileSync } from 'node:fs';
import { request } from 'node:http';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import WebSocket from 'ws';

// Isolate ~/.rift before importing anything that reads it.
const home = realpathSync(mkdtempSync(join(tmpdir(), 'rift-actions-')));
process.env.RIFT_HOME = home;
const { Actions, asksSomething, inputWarning, normalizeAction, permissionWarning, scriptCommand } = await import('../src/actions.js');
const { ALWAYS_CONFIRM, CONTROLS, controlCommand, normalizeControlArg, parseStartApps } = await import('../src/controls.js');
const { ControlWatch, parseControlState } = await import('../src/controlState.js');
const { fileCommand } = await import('../src/scriptFile.js');
const { EventBus } = await import('../src/events.js');
const { NullNotifier } = await import('../src/notify.js');
const { openDb } = await import('../src/db.js');
const { RiftServer } = await import('../src/server.js');

const paths = { helper: '/h/rift-control', script: 'C:\\r\\rift-control.ps1', systemRoot: 'C:\\Windows' };
const posix = process.platform !== 'win32';

/** These tests must not open windows on the screen: scripts here say `window: false`. */
const noWindow = async () => {
  throw new Error('A test tried to open a window');
};
function setup(dir = mkdtempSync(join(tmpdir(), 'rift-act-'))) {
  const db = openDb(':memory:');
  const bus = new EventBus(db);
  const notifier = new NullNotifier();
  const events: any[] = [];
  bus.on('event', (e) => events.push(e));
  return { actions: new Actions({ db, bus, notifier, resolveCwd: (c) => c, dir, openWindow: noWindow }), notifier, events, dir, db };
}
const script = (s: string, extra: object = {}) => ({ name: 'Job', kind: 'script', script: s, window: false, ...extra });
const alive = (pid: number) => {
  try {
    process.kill(pid, 0);
    return true;
  } catch {
    return false;
  }
};

describe('controls', () => {
  it('has a command for every control on macOS and Windows', () => {
    for (const os of ['darwin', 'win32'] as const) for (const c of CONTROLS) {
      const cmd = controlCommand(os, c, '40', paths);
      expect(cmd, `${os} ${c}`).toBeDefined();
      expect(cmd!.file).toMatch(os === 'darwin' ? /^\// : /^C:\\Windows\\/);
    }
  });
  it('builds the expected argv', () => {
    expect(controlCommand('darwin', 'lock', '', paths)).toEqual({ file: '/h/rift-control', args: ['lock'] });
    expect(controlCommand('darwin', 'openApp', '-n; rm', paths)!.args).toEqual(['-a', '-n; rm']);
    expect(controlCommand('win32', 'volume', '30', paths)!.args.slice(-5)).toEqual([paths.script, '-Action', 'volume', '-Value', '30']);
    expect(controlCommand('win32', 'openApp', 'App_x!App', paths)).toMatchObject({ args: ['shell:AppsFolder\\App_x!App'], ignoreExit: true });
    expect(controlCommand('win32', 'shutdown', '', paths)!.args).toEqual(['/s', '/t', '5']);
    expect(controlCommand('linux', 'volume', '1', paths)).toBeUndefined();
  });
  it('mute switches, or goes to the state asked for', () => {
    expect(controlCommand('darwin', 'mute', 'on', paths)!.args[1]).toBe('set volume output muted true');
    expect(controlCommand('darwin', 'mute', 'off', paths)!.args[1]).toBe('set volume output muted false');
    expect(controlCommand('darwin', 'mute', '', paths)!.args[1]).toContain('not (output muted');
    for (const [arg, set] of [['on', 'on'], ['off', 'off'], ['', 'toggle']]) expect(controlCommand('win32', 'mute', arg!, paths)!.args.slice(-3)).toEqual(['mute', '-Set', set]);
  });
  it('volume up and down go by a step, or as many as asked for', () => {
    const mac = (c: 'volumeUp' | 'volumeDown', arg = '') => controlCommand('darwin', c, arg, paths)!.args.filter((a) => a !== '-e');
    expect(mac('volumeUp')).toEqual(expect.arrayContaining(['set v to v + 10', 'set volume output volume v without output muted']));
    // Quieter never turns the sound back on.
    expect(mac('volumeDown', '30')).toEqual(expect.arrayContaining(['set v to v - 30', 'set volume output volume v output muted (output muted of s)']));
    expect(controlCommand('win32', 'volumeUp', '', paths)!.args.slice(-3)).toEqual(['volume-up', '-Value', '10']);
    expect(controlCommand('win32', 'volumeDown', '20', paths)!.args.slice(-3)).toEqual(['volume-down', '-Value', '20']);
    expect(controlCommand('linux', 'volumeUp', '', paths)).toBeUndefined();
  });
  it('reads only what it knows from the state helper', () => {
    expect(parseControlState('{"muted":true,"volume":25,"locked":false,"displayOff":false,"x":1}')).toEqual({ muted: true, volume: 25, locked: false, displayOff: false });
    expect(parseControlState('{"muted":"yes","volume":900}')).toEqual({});
    for (const bad of ['', 'oops', '[]', 'null', '3']) expect(parseControlState(bad)).toBeUndefined();
  });
  it('validates what they act on', () => {
    expect(normalizeControlArg('volume', '35')).toBe('35');
    for (const v of ['101', -1, '5"; beep', '', undefined, 1.5]) expect(() => normalizeControlArg('volume', v)).toThrow();
    expect(normalizeControlArg('openUrl', 'https://example.com/a b')).toBe('https://example.com/a%20b');
    for (const u of ['file:///etc/passwd', 'javascript:alert(1)', 'example.com', '-a Calculator']) expect(() => normalizeControlArg('openUrl', u)).toThrow();
    expect(() => normalizeControlArg('openApp', 'a"b')).toThrow();
  });
  it('reads the Windows app list', () => {
    expect(parseStartApps('[{"Name":"Édge","AppID":"MSEdge"},{"Name":null}]')).toEqual([{ id: 'MSEdge', name: 'Édge' }]);
    expect(parseStartApps('{"Name":"A","AppID":"b"}')).toEqual([{ id: 'b', name: 'A' }]);
    expect(parseStartApps('oops')).toEqual([]);
  });
});

describe.runIf(posix)('ControlWatch', () => {
  const lines = (s: string) => async () => ({ file: '/bin/sh', args: ['-c', s] });
  it('gives the state, follows changes and stops with its helper', async () => {
    const seen: any[] = [];
    const w = new ControlWatch({ wanted: () => true, onChange: (s) => seen.push(s), command: lines(`echo '{"muted":true}'; read x; `) });
    expect(await w.current()).toEqual({ muted: true });
    // Mute's own answer shows at once, and only a real change is announced.
    w.learned({ muted: false });
    w.learned({ muted: false });
    expect(seen).toEqual([{ muted: true }, { muted: false }]);
    const pid = (w as any).proc.pid;
    w.stop();
    await expect.poll(() => alive(pid), { timeout: 5000 }).toBe(false);
    expect((w as any).state).toEqual({});
    expect(seen).toHaveLength(2);
  });
  it("doesn't keep starting a helper that can't tell", async () => {
    let starts = 0;
    const w = new ControlWatch({ wanted: () => true, onChange: () => undefined, command: async () => (starts++, { file: '/usr/bin/false', args: [] }) });
    expect(await w.current()).toEqual({});
    w.stop();
    expect(await w.current()).toEqual({});
    expect(starts).toBe(1);
    w.stop();
  });
});

describe('normalizeAction', () => {
  const same = (c: string) => c;
  it('always confirms controls that cut the connection', () => {
    for (const control of ALWAYS_CONFIRM) expect(normalizeAction({ name: 'x', kind: 'control', control, confirm: false }, same).confirm).toBe(true);
  });
  it('never puts an unsafe id in a file name', () => {
    expect(normalizeAction(script('x', { id: '../../etc/x' }), same).id).toMatch(/^[\w-]{36}$/);
  });
  it('passes scripts by path, never inside the command', () => {
    expect(scriptCommand('darwin', '/s/a.sh')).toEqual({ file: '/bin/zsh', args: ['-l', '/s/a.sh'] });
    expect(scriptCommand('win32', 'C:\\s\\a.ps1').args.join(' ')).not.toContain('a.ps1');
  });
  it('picks what runs a script file, with its path as an argument of its own', () => {
    const mac = (f: string, first = '') => fileCommand('darwin', f, first)!.args.slice(4);
    expect(fileCommand('darwin', '/s/a b.sh', '')).toEqual({ file: '/bin/zsh', args: ['-l', '-c', 'exec "$@"', 'rift', 'bash', '/s/a b.sh'] });
    expect(mac('/s/x; rm -rf.py', '#!/usr/bin/env python3 -u\n')).toEqual(['/usr/bin/env', 'python3', '-u', '/s/x; rm -rf.py']);
    expect(mac('/s/a.py')).toEqual(['python3', '/s/a.py']);
    expect(mac('/s/a.command')).toEqual(['/bin/zsh', '/s/a.command']);
    expect(fileCommand('win32', 'C:\\a.ps1', '')).toBeUndefined();
    expect(fileCommand('win32', 'C:\\a.py', '')).toEqual({ file: 'python', args: ['C:\\a.py'] });
    expect(() => fileCommand('win32', 'C:\\a.txt', '')).toThrow();
  });
  it('runs scripts in a terminal window unless told not to', () => {
    for (const window of [undefined, null, true]) expect(normalizeAction({ name: 'x', kind: 'script', script: 'x', window }, same).window).toBe(true);
    expect(normalizeAction(script('x'), same).window).toBe(false);
    expect(normalizeAction({ name: 'x', kind: 'control', control: 'lock' }, same)).not.toHaveProperty('window');
  });
  it('has a time limit only when asked for one', () => {
    expect(normalizeAction(script('x'), same)).not.toHaveProperty('timeoutSec');
    expect(normalizeAction(script('x', { timeoutSec: 1800 }), same).timeoutSec).toBe(1800);
    for (const timeoutSec of [null, 0, -5, '60']) expect(normalizeAction(script('x', { timeoutSec }), same)).not.toHaveProperty('timeoutSec');
  });
  it('refuses incomplete actions', () => {
    for (const a of [script(' '), { name: '', kind: 'control', control: 'lock' }, { name: 'x', kind: 'control', control: 'explode' }, { name: 'x', kind: 'nope' }, { name: 'x', kind: 'shortcut' }]) expect(() => normalizeAction(a, same)).toThrow();
  });
});

describe.runIf(posix)('Actions', () => {
  it('runs a script, keeps its output and stores it owner-only', async () => {
    const { actions, events, dir, notifier } = setup();
    const a = actions.save(script('echo "héllo"; echo err >&2; printf last; echo "key=$ANTHROPIC_API_KEY"', { cwd: dir }));
    actions.run(a.id);
    expect((await actions.settled(a.id, 10_000))?.state).toBe('done');
    const { lines, run } = actions.output(a.id);
    expect(lines).toEqual(expect.arrayContaining(['héllo', 'err', 'lastkey=']));
    expect(run).toMatchObject({ state: 'done', exitCode: 0 });
    expect(statSync(join(dir, 'actions.json')).mode & 0o777).toBe(0o600);
    expect(events.filter((e) => e.type === 'action.state').map((e) => e.data.run.state)).toEqual(['running', 'done']);
    expect(events.every((e) => e.seq === 0)).toBe(true);
    expect(notifier.sent).toEqual([]);
  });

  it('reports failures without naming the action or its output', async () => {
    const { actions, notifier } = setup();
    const a = actions.save(script('echo secret-thing >&2; exit 3', { name: 'Private job' }));
    actions.run(a.id);
    expect(await actions.settled(a.id, 10_000)).toMatchObject({ state: 'failed', exitCode: 3, error: 'secret-thing' });
    expect(notifier.sent).toHaveLength(1);
    expect(JSON.stringify(notifier.sent)).not.toMatch(/secret|Private/);
  });

  it('recognises what macOS says when a permission is missing', () => {
    expect(permissionWarning('36:47: execution error: System Events got an error: osascript is not allowed to send keystrokes. (1002)')).toContain('> Accessibility');
    expect(permissionWarning('0:9: execution error: System Events got an error: osascript is not allowed assistive access. (-1719)')).toContain('> Accessibility');
    expect(permissionWarning('0:9: execution error: Not authorized to send Apple events to Finder. (-1743)')).toContain('> Automation');
    expect(permissionWarning('not allowed to send keystrokes. (1002)', 'Terminal')).toMatch(/Turn on Terminal .*If Terminal is already on, quit System Events/);
    for (const l of ['', 'Copied 1002 files', 'port (1002) is open', "Can't get window 1. Invalid index. (-1719)"]) expect(permissionWarning(l)).toBeUndefined();
  });

  it('tells a question from other output', () => {
    for (const p of ['Name? ', 'Password: ', 'Continue [y/N] ', '> ']) expect(asksSomething(p, false), p).toBe(true);
    for (const p of ['', 'Building...', ' 40%', 'Loading…']) expect(asksSomething(p, false), p).toBe(false);
    expect(asksSomething('', true)).toBe(true);
    for (const l of ['What is your name?', 'Overwrite (yes/no):']) expect(asksSomething('', false, l), l).toBe(true);
    for (const l of ['Press Ctrl+C to stop.', 'Done', 'Listening on:']) expect(asksSomething('', false, l), l).toBe(false);
  });

  it('recognises a script that wanted someone to type', () => {
    for (const l of ['EOFError: EOF when reading a line', 'sudo: a terminal is required to read the password; either use the -S option', 'stty: stdin isn\'t a terminal', 'the input device is not a TTY']) expect(inputWarning(l), l).toContain('Where it runs');
    for (const l of ['', 'Opened a terminal', 'Done']) expect(inputWarning(l)).toBeUndefined();
  });

  it.runIf(process.platform === 'darwin')('warns while a script that ignores the refusal goes on, once', async () => {
    const { actions, events } = setup();
    const a = actions.save(script("for i in 1 2; do echo 'osascript is not allowed to send keystrokes. (1002)' >&2; done; sleep 60"));
    actions.run(a.id);
    await expect.poll(() => actions.output(a.id).lines.length, { timeout: 10_000 }).toBe(2);
    expect(actions.get(a.id).run).toMatchObject({ state: 'running', warning: expect.stringContaining('Accessibility') });
    expect(events.filter((e) => e.type === 'action.state').map((e) => !!e.data.run.warning)).toEqual([false, true]);
    await actions.stop(a.id);
    // The next run starts clean.
    actions.save({ id: a.id, script: 'echo ok' });
    actions.run(a.id);
    expect((await actions.settled(a.id, 10_000))!.warning).toBeUndefined();
  });

  it('a second tap joins the run; Stop ends its children too', async () => {
    const { actions } = setup();
    const a = actions.save(script('sleep 60 & echo $!; wait'));
    const first = actions.run(a.id).run!.startedAt;
    await expect.poll(() => actions.output(a.id).lines.length, { timeout: 10_000 }).toBe(1);
    expect(actions.run(a.id).run!.startedAt).toBe(first);
    const child = Number(actions.output(a.id).lines[0]);
    expect(alive(child)).toBe(true);
    expect((await actions.stop(a.id)).run!.state).toBe('stopped');
    await expect.poll(() => alive(child), { timeout: 5000 }).toBe(false);
  });

  it('every tap on volume up counts, also while the last one is at work', async () => {
    const { actions, events } = setup();
    const a = actions.save({ name: 'Up', kind: 'control', control: 'volumeUp' });
    const steps: number[] = [];
    // Stands in for the real command: tests must not change this computer's volume.
    (actions as any).command = async (_a: unknown, _on: unknown, n: number) => (steps.push(n), { file: '/bin/sh', args: ['-c', `sleep 0.3; echo ${steps.length * 20}`], cwd: '/', env: process.env });
    for (let i = 0; i < 4; i++) actions.run(a.id);
    expect(await actions.settled(a.id, 10_000)).toMatchObject({ state: 'done', result: '40%' });
    expect(steps).toEqual([1, 3]);
    expect(events.filter((e) => e.type === 'action.state').map((e) => e.data.run.state)).toEqual(['running', 'done']);
    actions.run(a.id);
    await actions.settled(a.id, 10_000);
    expect(steps).toEqual([1, 3, 1]);
  });

  it('shows the message of a failed control, not how osascript wraps it', async () => {
    const { actions } = setup();
    const a = actions.save({ name: 'Up', kind: 'control', control: 'volumeUp' });
    (actions as any).command = async () => ({ file: '/bin/sh', args: ['-c', 'echo "12:34: execution error: No volume here (-2700)" >&2; exit 1'], cwd: '/', env: process.env });
    actions.run(a.id);
    expect(await actions.settled(a.id, 10_000)).toMatchObject({ state: 'failed', error: 'No volume here' });
  });

  it('stops at the time limit', async () => {
    const { actions } = setup();
    const a = actions.save(script('sleep 60'));
    (actions as any).items.find((x: any) => x.id === a.id).timeoutSec = 0.3;
    actions.run(a.id);
    const r = await actions.settled(a.id, 10_000);
    expect(r?.state).toBe('failed');
    expect(r?.error).toMatch(/time limit/);
  });

  it('asks first, and refuses drafts', () => {
    const { actions } = setup();
    const a = actions.save(script('true', { confirm: true, widget: true }));
    expect(() => actions.run(a.id)).toThrow(expect.objectContaining({ code: 'CONFIRM_REQUIRED' }));
    expect(() => actions.run(a.id, { viaWidget: true, confirmed: true })).toThrow(expect.objectContaining({ code: 'CONFIRM_REQUIRED' }));
    const d = actions.saveDraft({ name: 'D', script: 'true' });
    expect(d).toMatchObject({ draft: true, pinned: false, widget: false });
    // Pinning a draft doesn't approve it.
    expect(actions.save({ id: d.id, pinned: true }).draft).toBe(true);
    expect(() => actions.run(d.id, { confirmed: true })).toThrow(expect.objectContaining({ code: 'DRAFT' }));
    expect(actions.save({ id: d.id, draft: false }).draft).toBeUndefined();
    // Once approved, Claude can't change it any more.
    expect(() => actions.saveDraft({ id: d.id, name: 'D', script: 'evil' })).toThrow(expect.objectContaining({ code: 'NOT_A_DRAFT' }));
  });

  it('survives a restart and keeps a damaged file', async () => {
    const { actions, dir, db } = setup();
    const a = actions.save(script('true'));
    const again = new Actions({ db, bus: new EventBus(db), notifier: new NullNotifier(), resolveCwd: (c) => c, dir });
    expect(again.get(a.id).script).toBe('true');
    writeFileSync(join(dir, 'actions.json'), '{ nope');
    const { actions: fresh } = setup(dir);
    expect(fresh.all().length).toBeGreaterThan(0);
    const { readdirSync } = await import('node:fs');
    expect(readdirSync(dir).some((f) => f.includes('damaged'))).toBe(true);
  });

  it("runs the user's own file as it is now, with what its first line names", async () => {
    const { actions, dir } = setup();
    const file = join(dir, 'my job.py');
    // Not executable: linking it is enough.
    writeFileSync(file, '#!/bin/sh\necho "one $0"; pwd\n', { mode: 0o600 });
    const a = actions.save({ name: 'Mine', kind: 'script', file, script: 'echo ignored', window: false });
    expect(a).toMatchObject({ file });
    expect(a.script).toBeUndefined();
    const run = async () => {
      actions.run(a.id);
      const r = await actions.settled(a.id, 10_000);
      return { r, lines: actions.output(a.id).lines };
    };
    expect((await run()).lines).toEqual(expect.arrayContaining([`one ${file}`, realpathSync(dir)]));
    // Edited elsewhere: nothing to save in Rift.
    writeFileSync(file, '#!/bin/sh\necho two\n');
    expect((await run()).lines).toContain('two');
    expect((await actions.source(a.id)).content).toContain('echo two');
    // Other changes keep the link; going back to a typed script drops it.
    expect(actions.save({ id: a.id, name: 'Renamed', script: '' }).file).toBe(file);
    const { rmSync } = await import('node:fs');
    rmSync(file);
    expect((await run()).r).toMatchObject({ state: 'failed', error: expect.stringContaining('moved or deleted') });
    expect(actions.save({ id: a.id, file: '', script: 'true' })).not.toHaveProperty('file');
    // Never through Claude, and only real scripts.
    expect(actions.saveDraft({ name: 'D', script: 'echo hi', file: '/bin/sh' } as any).file).toBeUndefined();
    await expect(actions.source(actions.save({ name: 'x', kind: 'script', file: '/bin/ls' }).id)).rejects.toThrow(/program/);
    await expect(actions.source(actions.save({ name: 'x', kind: 'script', file: dir }).id)).rejects.toThrow(/folder/);
    expect(() => actions.save({ name: 'x', kind: 'script', file: 'relative.sh' })).toThrow();
  });

  it('one call sets the order and what is on Home', () => {
    const { actions } = setup();
    const [a, b, c] = ['A', 'B', 'C'].map((name) => actions.save(script('true', { name, pinned: name === 'A' })).id);
    const d = actions.saveDraft({ name: 'D', script: 'true' }).id;
    actions.reorder([c, a, b, d], [c, d]);
    expect(actions.all().slice(0, 4).map((x) => [x.name, x.pinned])).toEqual([['C', true], ['A', false], ['B', false], ['D', false]]);
    // The order alone leaves Home as it is.
    actions.reorder([a, c]);
    expect(actions.all().slice(0, 2).map((x) => [x.name, x.pinned])).toEqual([['A', false], ['C', true]]);
  });

  it('reorders and deletes', async () => {
    const { actions, dir } = setup();
    const a = actions.save(script('true', { name: 'A' }));
    actions.reorder([a.id]);
    expect(actions.all()[0].id).toBe(a.id);
    actions.run(a.id);
    await actions.settled(a.id, 10_000);
    const file = join(dir, 'actions', `${a.id}.sh`);
    expect(readFileSync(file, 'utf8')).toBe('true');
    await actions.delete(a.id);
    expect(existsSync(file)).toBe(false);
    expect(() => actions.get(a.id)).toThrow();
  });
});

describe.runIf(posix)('actions over the network', () => {
  const PORT = 18000 + Math.floor(Math.random() * 1000);
  const db = openDb(':memory:');
  let server: InstanceType<typeof RiftServer>;
  let token: string, deviceId: string;

  beforeAll(async () => {
    const cfg = { port: PORT, allowedRoots: [home], ntfyTopic: 't', ntfyServer: 'http://127.0.0.1:1', notifications: false, permissionMode: 'default' as const, autoHotReload: true };
    server = new RiftServer(db, cfg as any, new NullNotifier() as any);
    await server.listen();
    const c = server.auth.claim(server.auth.newPairCode(), 'Phone')!;
    ({ token, deviceId } = c);
  });
  afterAll(() => server.close());

  const post = (id: string, bearer?: string) =>
    fetch(`http://127.0.0.1:${PORT}/actions/run`, { method: 'POST', headers: bearer ? { authorization: `Bearer ${bearer}` } : {}, body: JSON.stringify({ id }) }).then(async (r) => ({ status: r.status, body: (await r.json()) as any }));

  async function client(tok: string) {
    const ws = new WebSocket(`ws://127.0.0.1:${PORT}/ws`);
    await new Promise((r) => ws.once('open', r));
    let n = 0;
    const call = (method: string, params: unknown = {}) =>
      new Promise<any>((res, rej) => {
        const id = ++n;
        const on = (raw: any) => {
          const m = JSON.parse(String(raw));
          if (m.id !== id) return;
          ws.off('message', on);
          m.error ? rej(Object.assign(new Error(m.error.message), { code: m.error.code })) : res(m.result);
        };
        ws.on('message', on);
        ws.send(JSON.stringify({ id, method, params }));
      });
    return { ws, call, hello: await call('hello', { protocolVersion: 1, token: tok }).catch((e) => e) };
  }

  it('the widget token runs widget actions and nothing else', async () => {
    const c = await client(token);
    expect(c.hello.capabilities).toContain('actions');
    const { actions } = await c.call('actions.list');
    expect(actions.length).toBeGreaterThan(0);
    const ok = await c.call('actions.save', script('echo hi', { widget: true }));
    const hidden = await c.call('actions.save', script('echo hi'));
    const asks = await c.call('actions.save', script('echo hi', { widget: true, confirm: true }));
    const { token: widget } = await c.call('actions.widgetToken');

    expect(await post(ok.id, widget)).toEqual({ status: 200, body: { state: 'done' } });
    expect((await post(hidden.id, widget)).body.code).toBe('NOT_ALLOWED');
    expect((await post(asks.id, widget)).body.code).toBe('CONFIRM_REQUIRED');
    expect((await post('nope', widget)).status).toBe(404);
    // Each token only works in its own place.
    expect((await post(ok.id, token)).status).toBe(401);
    const w = await client(widget);
    expect(w.hello.code).toBe('BAD_TOKEN');
    w.ws.close();

    // A new token replaces the old one; revoking the phone ends the widget too.
    const { token: second } = await c.call('actions.widgetToken');
    expect((await post(ok.id, widget)).status).toBe(401);
    expect((await post(ok.id, second)).status).toBe(200);
    server.auth.revoke(deviceId);
    expect((await post(ok.id, second)).status).toBe(401);
    for (let i = 0; i < 2; i++) await post(ok.id);
    expect((await post(ok.id, second)).status).toBe(429);
    c.ws.close();
  });

  it('the widget can follow its own actions, and no others', async () => {
    const pair = () => server.auth.claim(server.auth.newPairCode(), 'Phone 3')!;
    const c = await client(pair().token);
    const { token: widget } = await c.call('actions.widgetToken');
    const state = (bearer: string | undefined, body: object = {}) =>
      fetch(`http://127.0.0.1:${PORT}/actions/state`, { method: 'POST', headers: { 'x-forwarded-for': '100.64.0.9', ...(bearer ? { authorization: `Bearer ${bearer}` } : {}) }, body: JSON.stringify(body) }).then(async (r) => ({ status: r.status, body: (await r.json()) as any }));
    const mine = await c.call('actions.save', script('sleep 1; exit 3', { name: 'Private job', widget: true }));
    const other = await c.call('actions.save', script('true'));
    expect((await state(widget)).body.runs[mine.id]).toBeNull();
    await c.call('actions.run', { id: mine.id });
    const now = await state(widget);
    expect(now.body.runs[mine.id]).toBe('running');
    expect(now.body.runs).not.toHaveProperty(other.id);
    // Waits for the end, and says only how it went.
    const end = await state(widget, { id: mine.id, wait: 20 });
    expect(end.body.runs[mine.id]).toBe('failed');
    expect(JSON.stringify(end.body)).not.toContain('Private');
    // It never runs anything, and takes the widget token only.
    expect((await state(widget, { id: other.id, wait: 20 })).status).toBe(200);
    expect(server.actions.get(other.id).run).toBeUndefined();
    expect((await state(undefined)).status).toBe(401);
    c.ws.close();
  });

  it("a phone can't link a file or read one it names", async () => {
    const c = await client(server.auth.claim(server.auth.newPairCode(), 'Phone 2')!.token);
    await expect(c.call('actions.save', { name: 'x', kind: 'script', file: '/etc/hosts' })).rejects.toThrow('Rift Desktop');
    await expect(c.call('actions.file', { path: '/etc/hosts' })).rejects.toThrow();
    c.ws.close();
  });

  it('serves Rift Desktop through the admin socket', async () => {
    const admin = (path: string, body: unknown = {}) =>
      new Promise<any>((resolve, reject) => {
        const req = request({ socketPath: join(home, 'admin.sock'), path, method: 'POST' }, (res) => {
          let b = '';
          res.on('data', (c) => (b += c));
          res.on('end', () => resolve({ status: res.statusCode, body: b ? JSON.parse(b) : undefined }));
        });
        req.on('error', reject);
        req.end(JSON.stringify(body));
      });
    const a = (await admin('/actions/save', script('echo desk'))).body;
    await admin('/actions/run', { id: a.id });
    await expect.poll(async () => (await admin('/actions/log', { id: a.id })).body.run.state, { timeout: 10_000 }).toBe('done');
    expect((await admin('/actions/log', { id: a.id })).body.lines).toEqual(['desk']);
    expect((await admin('/actions/widgetToken')).status).toBe(404);
  });
});
