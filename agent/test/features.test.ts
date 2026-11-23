import { describe, expect, it } from 'vitest';
import { mkdtempSync, realpathSync } from 'node:fs';
import { homedir, tmpdir } from 'node:os';
import { join } from 'node:path';

// Isolate ~/.rift (loadConfig writes the config).
const riftHome = realpathSync(mkdtempSync(join(tmpdir(), 'rift-home-')));
process.env.RIFT_HOME = riftHome;
const { Session, SessionManager } = await import('../src/sessions.js');
const { openDb } = await import('../src/db.js');
const { EventBus } = await import('../src/events.js');
const { QuotaGuard } = await import('../src/quota.js');
const { NullNotifier } = await import('../src/notify.js');
const { loadConfig, normalizeMaxTurns, DEFAULT_MAX_TURNS } = await import('../src/config.js');
const { Projects } = await import('../src/projects.js');
const { homeDir } = await import('../src/paths.js');
const { parsePmset, parseNetstatMac, parseProcNetDev, parseNetstatWin, parseWinBattery, parseSensorLine } = await import('../src/stats.js');
const { Ring, defaultShell, shellEnv } = await import('../src/terminal.js');

function manager() {
  const db = openDb(':memory:');
  const bus = new EventBus(db);
  const mgr = new SessionManager(db, loadConfig(), bus, new QuotaGuard(db, bus, new NullNotifier()), new NullNotifier(), () => {});
  return { db, bus, mgr };
}

/** A session with a pending request, as canUseTool would leave it. */
function pending(mgr: InstanceType<typeof SessionManager>, kind: 'plan' | 'permission' | 'question') {
  const s = new Session(mgr, '/tmp/p', {});
  let result: any;
  s.pending.set('r1', { kind, input: { plan: 'x' }, toolName: kind === 'plan' ? 'ExitPlanMode' : 'Bash', resolve: (r: any) => (result = r) } as any);
  return { s, result: () => result };
}

describe('turn limit', () => {
  it('migrates the old default of 40 unless the user picked it, and clamps', () => {
    expect(normalizeMaxTurns(40)).toBe(DEFAULT_MAX_TURNS);
    expect(normalizeMaxTurns(40, true)).toBe(40);
    expect(normalizeMaxTurns(120)).toBe(120);
    expect(normalizeMaxTurns(5000)).toBe(1000);
    expect(normalizeMaxTurns(0)).toBe(1);
    expect(normalizeMaxTurns('x')).toBe(DEFAULT_MAX_TURNS);
    expect(loadConfig().maxTurns).toBe(DEFAULT_MAX_TURNS);
  });
});

describe('plan approval and questions', () => {
  it('approves a plan into the chosen permission mode', () => {
    const { mgr } = manager();
    const { s, result } = pending(mgr, 'plan');
    s.respondPermission('r1', 'allow', undefined, 'acceptEdits');
    expect(result()).toMatchObject({ behavior: 'allow', updatedPermissions: [{ type: 'setMode', mode: 'acceptEdits', destination: 'session' }] });
  });

  it('refuses an unknown mode and ignores mode for ordinary permissions', () => {
    const { mgr } = manager();
    const plan = pending(mgr, 'plan');
    expect(() => plan.s.respondPermission('r1', 'allow', undefined, 'plan')).toThrow(/Unknown mode/);
    const perm = pending(mgr, 'permission');
    perm.s.respondPermission('r1', 'allow', undefined, 'acceptEdits');
    expect(perm.result().updatedPermissions).toBeUndefined();
  });

  it('declines a question so Claude carries on', () => {
    const { mgr } = manager();
    const { s, result } = pending(mgr, 'question');
    s.declineQuestion('r1');
    expect(result()).toMatchObject({ behavior: 'deny' });
    expect(result().message).toMatch(/skipped/);
    expect(() => s.declineQuestion('r1')).toThrow(/No such question/);
  });
});

describe('free chats in the home folder', () => {
  it('allows home for sessions only, and marks those sessions general', () => {
    const { db, mgr } = manager();
    const root = realpathSync(mkdtempSync(join(tmpdir(), 'rift-root-')));
    const projects = new Projects(db, { ...loadConfig(), allowedRoots: [root] });
    expect(projects.assertSessionDir(homedir())).toBe(homeDir());
    expect(projects.assertSessionDir('~')).toBe(homeDir());
    expect(projects.assertSessionDir(root)).toBe(root);
    expect(() => projects.assertAllowed(homedir())).toThrow();
    expect(() => projects.assertSessionDir(join(homedir(), 'Library'))).toThrow();
    expect(new Session(mgr, homeDir(), {}).general).toBe(true);
    expect(new Session(mgr, root, {}).general).toBe(false);
  });

  it('remembers the last free chat without listing home as a project', async () => {
    const { db } = manager();
    const root = realpathSync(mkdtempSync(join(tmpdir(), 'rift-root-')));
    const projects = new Projects(db, { ...loadConfig(), allowedRoots: [root] });
    projects.setLastSession(homeDir(), 'abc');
    expect(projects.lastSession(homeDir())).toBe('abc');
    expect((await projects.list()).some((p) => p.path === homeDir())).toBe(false);
  });
});

describe('system stats parsers', () => {
  it('reads pmset on battery, charging and on AC', () => {
    expect(parsePmset("Now drawing from 'Battery Power'\n -InternalBattery-0 (id=1)\t76%; discharging; 4:05 remaining present: true")).toEqual({ percent: 76, charging: false, plugged: false, minutesLeft: 245 });
    expect(parsePmset("Now drawing from 'AC Power'\n -InternalBattery-0 (id=1)\t40%; charging; 1:10 remaining present: true")).toMatchObject({ percent: 40, charging: true, plugged: true, minutesLeft: undefined });
    expect(parsePmset("Now drawing from 'AC Power'\n -InternalBattery-0 (id=1)\t100%; charged; 0:00 remaining present: true")).toMatchObject({ percent: 100, plugged: true });
    expect(parsePmset("Now drawing from 'AC Power'\n")).toBeNull();
  });

  it('sums real interfaces once from macOS netstat', () => {
    const out = [
      'Name       Mtu   Network       Address            Ipkts Ierrs     Ibytes    Opkts Oerrs     Obytes  Coll',
      'lo0        16384 <Link#1>                       5458229     0 2449917984  5458229     0 2449917984     0',
      'lo0        16384 127           127.0.0.1        5458229     - 2449917984  5458229     - 2449917984     -',
      'en0        1500  <Link#11>   a4:83:e7:00:00:01  1000     0     500000     900     0     300000     0',
      'en0        1500  192.168.1     192.168.1.20     1000     -     500000     900     -     300000     -',
      'gif0*      1280  <Link#2>                             0     0          0        0     0          0     0',
      'utun0      1380  <Link#20>                          10     0       1000       20     0       2000     0',
    ].join('\n');
    expect(parseNetstatMac(out)).toEqual({ rx: 501000, tx: 302000 });
  });

  it('reads /proc/net/dev, netstat -e and Win32_Battery', () => {
    const dev = 'Inter-|   Receive\n face |bytes packets\n    lo: 100 1 0 0 0 0 0 0 100 1 0 0 0 0 0 0\n  eth0: 2000 10 0 0 0 0 0 0 3000 12 0 0 0 0 0 0\n';
    expect(parseProcNetDev(dev)).toEqual({ rx: 2000, tx: 3000 });
    expect(parseNetstatWin('Interface Statistics\n\n                           Received            Sent\n\nBytes                    123456789      98765432\nUnicast packets             1              2\n')).toEqual({ rx: 123456789, tx: 98765432 });
    expect(parseWinBattery('{"EstimatedChargeRemaining":55,"BatteryStatus":1,"EstimatedRunTime":120}')).toEqual({ percent: 55, charging: false, plugged: false, minutesLeft: 120 });
    expect(parseWinBattery('{"EstimatedChargeRemaining":80,"BatteryStatus":6,"EstimatedRunTime":71582788}')).toMatchObject({ charging: true, plugged: true, minutesLeft: undefined });
    expect(parseWinBattery('')).toBeNull();
  });

  it('reads the sensor helper line', () => {
    expect(parseSensorLine('{"cpuC":43.44,"state":"fair"}')).toEqual({ cpuC: 43.4, state: 'fair' });
    expect(parseSensorLine('{"state":"nominal"}')).toEqual({ state: 'nominal' });
    expect(parseSensorLine('{"cpuC":999}')).toBeNull();
    expect(parseSensorLine('garbage')).toBeNull();
  });
});

describe('terminal', () => {
  it('keeps only the newest scrollback', () => {
    const r = new Ring(10);
    r.push('hello ');
    r.push('world');
    expect(r.text()).toBe('ello world');
    r.push('0123456789ABC');
    expect(r.text()).toBe('3456789ABC');
  });

  it('starts a login shell as an argv and strips Anthropic credentials', () => {
    expect(defaultShell({ SHELL: '/bin/fish' }, 'darwin', () => true)).toEqual({ file: '/bin/fish', args: ['-l'] });
    expect(defaultShell({}, 'darwin', () => false)).toEqual({ file: '/bin/zsh', args: ['-l'] });
    expect(defaultShell({}, 'linux', () => false).file).toBe('/bin/bash');
    expect(defaultShell({ SystemRoot: 'C:\\Windows', ProgramFiles: 'C:\\PF' }, 'win32', () => false).file).toMatch(/powershell\.exe$/);
    const env = shellEnv({ PATH: '/bin', ANTHROPIC_API_KEY: 'k', ANTHROPIC_BASE_URL: 'u' });
    expect(env).toEqual({ PATH: '/bin', TERM: 'xterm-256color', COLORTERM: 'truecolor' });
  });
});
