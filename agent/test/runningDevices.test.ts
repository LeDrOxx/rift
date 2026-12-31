import { afterAll, describe, expect, it } from 'vitest';
import { chmodSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

// A fake SDK whose adb reports one emulator until it is told to quit. HOME has no CoreSimulator
// folder, as on a computer without Xcode, so no simulator tool may be called.
const home = mkdtempSync(join(tmpdir(), 'rift-devs-'));
const log = join(home, 'calls');
const gone = join(home, 'gone');
mkdirSync(join(home, 'platform-tools'));
writeFileSync(
  join(home, 'platform-tools', 'adb'),
  `#!/bin/sh
echo "$@" >> '${log}'
case "$*" in
  devices) echo 'List of devices attached'; [ -e '${gone}' ] || printf 'emulator-5554\\tdevice\\n'; printf 'R5CT1\\tdevice\\n' ;;
  *'avd name') printf 'Pixel_9\\r\\nOK\\r\\n' ;;
  *'emu kill') touch '${gone}' ;;
esac
`,
);
mkdirSync(join(home, 'emulator'));
writeFileSync(join(home, 'emulator', 'emulator'), `#!/bin/sh\necho "$@" >> '${log}'\necho Pixel_9\n`);
for (const f of ['platform-tools/adb', 'emulator/emulator']) chmodSync(join(home, f), 0o755);
process.env.HOME = home;
process.env.ANDROID_HOME = home;
const { Devices } = await import('../src/devices.js');

afterAll(() => rmSync(home, { recursive: true, force: true }));

describe.skipIf(process.platform === 'win32')('running devices', () => {
  it('lists running emulators only, without listing AVDs', async () => {
    expect(await new Devices().running()).toEqual([{ id: 'emulator-5554', serial: 'emulator-5554', avd: 'Pixel_9', platform: 'android', name: 'Pixel 9', state: 'booted' }]);
    expect(readFileSync(log, 'utf8')).not.toContain('list-avds');
  });

  it('is empty once the emulator was shut down', async () => {
    await new Devices().shutdown('emulator-5554');
    expect(readFileSync(log, 'utf8')).toContain('-s emulator-5554 emu kill');
    expect(await new Devices().running()).toEqual([]);
  });
});
