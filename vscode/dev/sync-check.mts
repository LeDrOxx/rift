// Headless check: two clients of the local agent see the same session and each other's focus changes.
import { RiftClient } from '../src/client.ts';
const mem = () => { let t: string | undefined; return { get: async () => t, set: async (v: string) => { t = v; }, clear: async () => { t = undefined; } }; };
const wait = (c: RiftClient) => new Promise<void>((r) => { if (c.state === 'connected') r(); else c.on('state', (s) => s === 'connected' && r()); });
const project = process.env.HOME + '/Workspace/oomco-ksa2';
const a = new RiftClient(mem()), b = new RiftClient(mem());
a.start(); b.start();
await Promise.all([wait(a), wait(b)]);
console.log('both connected (auto-paired via admin socket)');
await a.call('projects.open', { path: project });
const sa = await a.call('session.resumeLast', { project });
const sb = await b.call('session.resumeLast', { project });
console.log('same session on both:', sa.id === sb.id, `(${sa.id.slice(0, 8)})`);
const list = await a.call('session.list', { project });
console.log('history entries:', list.length, '· first:', list[0]?.title);
const t = await a.call('session.transcript', { id: sa.id });
console.log('transcript items:', t.length);
const focusSeen = new Promise<any>((r) => a.on('event', (ev) => ev.type === 'session.focus' && r(ev)));
const other = list.find((s: any) => s.id !== sa.id && !String(s.id).startsWith('desk:'));
if (other) {
  await b.call('session.open', { id: other.id });
  const ev = await Promise.race([focusSeen, new Promise((r) => setTimeout(() => r(null), 3000))]);
  console.log('A saw B switch session:', !!ev, ev ? `→ ${ev.data.sessionId.slice(0, 8)} by ${ev.data.by}` : '');
  await b.call('session.open', { id: sa.id }); // restore
}
a.dispose(); b.dispose();
process.exit(0);
