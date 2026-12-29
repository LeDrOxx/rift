import { existsSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { RIFT_DIR } from './config.js';
import { run } from './proc.js';

const here = dirname(fileURLToPath(import.meta.url));

/** A file shipped in `agent/native` (next to both `src/` and `dist/`). */
export const nativeFile = (name: string) => join(here, '..', 'native', name);

/** A macOS helper binary: next to the packaged runtime, or built into ~/.rift/bin in a dev checkout. */
export function helperPath(name: string): string | undefined {
  return [join(here, '..', 'bin', name), join(RIFT_DIR, 'bin', name)].find((p) => existsSync(p));
}

/** One build per helper; never retried in the same run. */
const builds = new Map<string, Promise<string | undefined>>();

/** Dev checkout: compiles `agent/native/<name>.swift` once with the Swift toolchain. */
export function buildHelper(name: string): Promise<string | undefined> {
  const found = helperPath(name);
  if (found) return Promise.resolve(found);
  const src = nativeFile(`${name}.swift`);
  if (process.platform !== 'darwin' || !existsSync(src) || !existsSync('/usr/bin/swiftc')) return Promise.resolve(undefined);
  let b = builds.get(name);
  if (!b) {
    const arch = process.arch === 'arm64' ? 'arm64' : 'x86_64';
    b = run('/bin/mkdir', ['-p', join(RIFT_DIR, 'bin')])
      .then(() => run('/usr/bin/swiftc', ['-O', '-target', `${arch}-apple-macos13`, src, '-o', join(RIFT_DIR, 'bin', name)], { timeout: 180_000 }))
      .then(() => helperPath(name))
      .catch(() => undefined);
    builds.set(name, b);
  }
  return b;
}
