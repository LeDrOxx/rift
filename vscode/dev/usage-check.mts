import { RiftClient } from '../src/client.ts';
let tok: string | undefined;
const c = new RiftClient({ get: async () => tok, set: async (t) => { tok = t; }, clear: async () => { tok = undefined; } });
c.start();
await new Promise<void>((r) => c.on('state', (s) => s === 'connected' && r()));
const u = await c.call('usage.get', { force: true });
console.log(u.available, u.subscription, u.windows.map((w: any) => `${w.label}: ${w.usedPercent}% used, resets ${new Date(w.resetsAt).toLocaleString()}`), 'extra:', u.extraUsageEnabled);
console.log('device', c.hello.deviceId);
c.dispose(); process.exit(0);
