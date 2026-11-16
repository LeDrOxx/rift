import { createServer } from 'node:net';
import type { Device } from '../devices.js';
import { run, runOk, TOOLS } from '../proc.js';

/** The id the platform tools want: simulator UDID or adb serial. */
export const deviceTarget = (d: Device) => (d.platform === 'android' ? (d.serial ?? d.id) : d.id);

/** Starts an installed app (bundle id / application id). */
export async function launchApp(d: Device, appId: string): Promise<void> {
  if (d.platform === 'ios') await runOk(TOOLS.xcrun, ['simctl', 'launch', '--terminate-running-process', d.id, appId]);
  else await runOk(TOOLS.adb, ['-s', deviceTarget(d), 'shell', 'monkey', '-p', appId, '-c', 'android.intent.category.LAUNCHER', '1']);
}

/** Stops an app on the device; ignores "not running". */
export async function terminateApp(d: Device, appId: string): Promise<void> {
  if (d.platform === 'ios') await run(TOOLS.xcrun, ['simctl', 'terminate', d.id, appId]);
  else await run(TOOLS.adb, ['-s', deviceTarget(d), 'shell', 'am', 'force-stop', appId]);
}

/** Bundle / application ids are reverse-DNS; anything else is not passed to a device tool. */
export const validAppId = (id: string) => /^[A-Za-z][\w-]*(\.[\w-]+)+$/.test(id);

/** First free localhost TCP port at or after `from`. */
export async function freePort(from: number, avoid: Set<number> = new Set()): Promise<number> {
  for (let p = from; p < from + 100; p++) {
    if (avoid.has(p)) continue;
    const ok = await new Promise<boolean>((resolve) => {
      const s = createServer();
      s.once('error', () => resolve(false));
      s.listen(p, '127.0.0.1', () => s.close(() => resolve(true)));
    });
    if (ok) return p;
  }
  throw new Error(`No free port near ${from}`);
}
