import { describe, expect, it } from 'vitest';
import { mkdtempSync, realpathSync, readFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

// Isolate ~/.rift: configure() saves the config.
const home = realpathSync(mkdtempSync(join(tmpdir(), 'rift-home-')));
process.env.RIFT_HOME = home;
const { Session, SessionManager } = await import('../src/sessions.js');
const { openDb } = await import('../src/db.js');
const { EventBus } = await import('../src/events.js');
const { QuotaGuard } = await import('../src/quota.js');
const { NullNotifier } = await import('../src/notify.js');
const { loadConfig } = await import('../src/config.js');

/** A Session with a fake running Claude, so configure() can be exercised without spawning one. */
function fakeSession(mgr: InstanceType<typeof SessionManager>, applied: Array<string | null>) {
  const s = new Session(mgr, '/tmp/p', {});
  (s as any).q = { applyFlagSettings: async (f: { effortLevel: string | null }) => void applied.push(f.effortLevel) };
  s.state = 'idle';
  (mgr as any).live.set(s.id, s);
  return s;
}

describe('effort', () => {
  it('applies to every open session and becomes the default for new ones', async () => {
    const db = openDb(':memory:');
    const bus = new EventBus(db);
    const cfg = { ...loadConfig(), effort: 'medium' as const };
    const mgr = new SessionManager(db, cfg, bus, new QuotaGuard(db, bus, new NullNotifier()), new NullNotifier(), () => {});
    const a: Array<string | null> = [];
    const b: Array<string | null> = [];
    const s1 = fakeSession(mgr, a);
    const s2 = fakeSession(mgr, b);
    const settings: any[] = [];
    bus.on('event', (ev: any) => ev.type === 'session.settings' && settings.push([ev.sessionId, ev.data.effort]));

    const r = await s1.configure({ effort: 'high' });
    expect(r.effort).toBe('high');
    expect(a).toEqual(['high']);
    expect(b).toEqual(['high']);
    expect(s2.effort).toBe('high');
    expect(settings).toContainEqual([s2.id, 'high']);
    expect(JSON.parse(readFileSync(join(home, 'config.json'), 'utf8')).effort).toBe('high');
    expect(new Session(mgr, '/tmp/p', {}).effort).toBe('high');

    await s2.configure({ effort: null });
    expect(s1.effort).toBeUndefined();
    expect(a).toEqual(['high', null]);
  });
});
