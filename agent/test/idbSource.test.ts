import { spawn } from 'node:child_process';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { stopChild, TOOLS } from '../src/proc.js';
import { orphanCompanions, stopOrphanCompanions } from '../src/stream/idbOrphans.js';
import { IdbSource } from '../src/stream/idbSource.js';

const FAKE = fileURLToPath(new URL('./fixtures/fake-idb-companion.mjs', import.meta.url));
const FAST = { stallMs: 200, recoverGapMs: 50, maxRecoverGapMs: 100, healthyMs: 300, killGraceMs: 200, startMs: 3000, describeMs: 500, tickMs: 20 };

const alive = (pid: number) => {
  try {
    process.kill(pid, 0);
    return true;
  } catch {
    return false;
  }
};

describe.skipIf(process.platform === 'win32')('idb companion lifecycle', () => {
  const realCompanion = TOOLS.idbCompanion;
  let dir: string;
  let pidFile: string;
  let src: IdbSource;
  let errors: string[];
  let ended: number;

  const pids = () => readFileSync(pidFile, 'utf8').split('\n').filter(Boolean).map(Number);
  const running = () => pids().filter(alive);
  const mode = (m: string) => (process.env.FAKE_IDB_MODE = m);
  const create = (timing = {}) => {
    src = new IdbSource('FAKE0000-TEST', { ...FAST, ...timing });
    src.on('error', (e: Error) => errors.push(e.message));
    src.on('end', () => ended++);
    return src;
  };

  beforeEach(() => {
    vi.spyOn(console, 'error').mockImplementation(() => undefined);
    dir = mkdtempSync(join(tmpdir(), 'rift-idbtest-'));
    pidFile = join(dir, 'pids');
    writeFileSync(pidFile, '');
    process.env.FAKE_IDB_PIDS = pidFile;
    delete process.env.FAKE_IDB_POLITE;
    TOOLS.idbCompanion = FAKE;
    errors = [];
    ended = 0;
  });

  afterEach(async () => {
    await src?.stop();
    for (const pid of running()) process.kill(pid, 'SIGKILL');
    TOOLS.idbCompanion = realCompanion;
    rmSync(dir, { recursive: true, force: true });
    vi.restoreAllMocks();
  });

  it('stop() kills a companion that ignores SIGTERM', async () => {
    mode('silent');
    await create({ stallMs: 60_000 }).start('balanced');
    expect(running()).toHaveLength(1);
    await src.stop();
    expect(running()).toEqual([]);
    expect(errors).toEqual([]);
  });

  it('caps failed recoveries, reports it, and leaves no process behind', async () => {
    mode('silent');
    await create({ maxRecoveries: 3 }).start('balanced');
    let most = 0;
    const poll = setInterval(() => (most = Math.max(most, running().length)), 10);
    await vi.waitFor(() => expect(ended).toBe(1), { timeout: 20_000, interval: 20 });
    clearInterval(poll);
    expect(pids()).toHaveLength(4); // the first one plus three recoveries
    expect(most).toBe(1); // each is gone before the next starts
    expect(running()).toEqual([]);
    expect(errors).toEqual([expect.stringContaining('no video after 3 restarts')]);
    await new Promise((r) => setTimeout(r, 600));
    expect(pids()).toHaveLength(4);
  });

  it('recovers when the next companion has video, and starts counting again', async () => {
    mode('silent');
    await create({ maxRecoveries: 2 }).start('balanced');
    await vi.waitFor(() => expect(pids()).toHaveLength(2), { timeout: 10_000, interval: 10 });
    mode('video'); // the next companion works
    await vi.waitFor(() => expect((src as any).videoSince).toBeGreaterThan(0), { timeout: 10_000, interval: 10 });
    expect((src as any).recoveries).toBe(2);
    await vi.waitFor(() => expect((src as any).recoveries).toBe(0), { timeout: 5000, interval: 10 });
    expect(running()).toHaveLength(1);
    expect(errors).toEqual([]);
    expect(ended).toBe(0);
  });

  it.each([
    ['never opens its socket', 'no-socket', /did not start/],
    ['exits at once', 'exit', /did not start: exited \(3\)/],
    ['never answers', 'no-describe', /DEADLINE/i],
  ])('a failed start leaves no process behind when it %s', async (_name, m, message) => {
    mode(m);
    await expect(create({ startMs: 1000 }).start('balanced')).rejects.toThrow(message);
    expect(pids()).toHaveLength(1);
    expect(running()).toEqual([]);
  });

  it('a missing binary is an error, not a crash', async () => {
    TOOLS.idbCompanion = join(dir, 'nope');
    await expect(create().start('balanced')).rejects.toThrow(/did not start: .*ENOENT/);
  });

  it('stop() during a recovery does not start another companion', async () => {
    mode('silent');
    await create().start('balanced');
    await vi.waitFor(() => expect((src as any).recovering).toBe(true), { timeout: 5000, interval: 5 });
    await src.stop();
    await vi.waitFor(() => expect((src as any).recovering).toBe(false), { timeout: 5000, interval: 5 });
    expect(pids()).toHaveLength(1);
    expect(running()).toEqual([]);
    expect(errors).toEqual([]);
  });

  it('stopChild gives a well-behaved child its clean exit', async () => {
    mode('no-socket');
    process.env.FAKE_IDB_POLITE = '1';
    const child = spawn(FAKE, [], { stdio: 'ignore' });
    await vi.waitFor(() => expect(pids()).toHaveLength(1), { timeout: 5000 });
    await stopChild(child, 5000);
    expect(child.exitCode).toBe(0);
  });
});

describe('orphaned companions', () => {
  const line = (pid: number, ppid: number, exe: string, sock: string) => `${pid} ${ppid} ${exe} --udid 7B69 --grpc-domain-sock ${sock}`;

  it('matches only ours, and only without a parent', () => {
    const ps = [
      line(10, 1, '/opt/homebrew/bin/idb_companion', '/var/T/rift-idb-7B69-0.sock'),
      line(11, 500, '/opt/homebrew/bin/idb_companion', '/var/T/rift-idb-7B69-1.sock'), // running agent
      line(12, 1, '/opt/homebrew/bin/idb_companion', '/tmp/idb/7B69_companion.sock'), // someone else's
      line(13, 1, '/opt/homebrew/bin/idb_companion', '/tmp/rift-idb-dir/other.sock'),
      line(14, 1, '/bin/zsh -c /opt/homebrew/bin/idb_companion', '/var/T/rift-idb-7B69-2.sock'),
      '15 1 /opt/homebrew/bin/idb_companion --udid 7B69 --grpc-port 10882',
      '16 1 grep rift-idb-7B69-0.sock',
      line(1, 0, '/sbin/launchd', 'x'),
    ].join('\n');
    expect(orphanCompanions(ps)).toEqual([10]);
  });

  it.runIf(process.platform === 'darwin')('kills one that ignores SIGTERM, and spares a PID no longer listed', async () => {
    const stubborn = () => spawn(process.execPath, ['-e', 'process.on("SIGTERM",()=>{});setInterval(()=>{},1e3);console.log("up")'], { stdio: ['ignore', 'pipe', 'ignore'] });
    const [a, b] = [stubborn(), stubborn()];
    try {
      await Promise.all([a, b].map((c) => new Promise((r) => c.stdout!.once('data', r))));
      const entry = (pid: number) => line(pid, 1, 'idb_companion', '/T/rift-idb-7B69-0.sock');
      const lists = [`${entry(a.pid!)}\n${entry(b.pid!)}`, entry(a.pid!)];
      const gone = new Promise((r) => a.once('exit', (_c, s) => r(s)));
      // The list is injected: the real one could match leftovers on the developer's Mac.
      expect(await stopOrphanCompanions(async () => lists.shift()!, 100)).toBe(2);
      expect(await gone).toBe('SIGKILL');
      expect(b.exitCode ?? b.signalCode).toBeNull();
    } finally {
      a.kill('SIGKILL');
      b.kill('SIGKILL');
    }
  });
});
