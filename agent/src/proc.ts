import { execFile, type ExecFileOptions } from 'node:child_process';
import { existsSync } from 'node:fs';
import { homedir } from 'node:os';
import { join } from 'node:path';

export interface RunResult {
  stdout: string;
  stderr: string;
  code: number;
}

/** Runs a binary with an argument array (never a shell string). Resolves even on non-zero exit. */
export function run(cmd: string, args: string[], opts: ExecFileOptions & { input?: string } = {}): Promise<RunResult> {
  return new Promise((resolve, reject) => {
    const child = execFile(
      cmd,
      args,
      { maxBuffer: 64 * 1024 * 1024, encoding: 'utf8', env: toolEnv(), ...opts },
      (err, stdout, stderr) => {
        if (err && (err as NodeJS.ErrnoException).code === 'ENOENT') return reject(new Error(`${cmd} not found`));
        resolve({ stdout: String(stdout), stderr: String(stderr), code: err ? Number((err as any).code ?? 1) : 0 });
      },
    );
    if (opts.input !== undefined) child.stdin?.end(opts.input);
  });
}

/** Like run() but returns raw stdout bytes (screenshots etc.). */
export function runBuffer(cmd: string, args: string[], timeout = 30_000): Promise<Buffer> {
  return new Promise((resolve, reject) => {
    execFile(cmd, args, { maxBuffer: 64 * 1024 * 1024, encoding: 'buffer', env: toolEnv(), timeout }, (err, stdout, stderr) => {
      if (err) return reject(new Error(`${cmd} failed: ${String(stderr).trim() || err.message}`));
      resolve(stdout);
    });
  });
}

export async function runOk(cmd: string, args: string[], opts: ExecFileOptions = {}): Promise<string> {
  const r = await run(cmd, args, opts);
  if (r.code !== 0) throw new Error(`${cmd} ${args.join(' ')} failed: ${r.stderr.trim() || r.stdout.trim()}`);
  return r.stdout;
}

const ANDROID_HOME = process.env.ANDROID_HOME ?? process.env.ANDROID_SDK_ROOT ?? join(homedir(), 'Library/Android/sdk');

export const TOOLS = {
  adb: join(ANDROID_HOME, 'platform-tools/adb'),
  // The modern emulator lives in $ANDROID_HOME/emulator, not the deprecated tools/emulator.
  emulator: join(ANDROID_HOME, 'emulator/emulator'),
  xcrun: '/usr/bin/xcrun',
  git: '/usr/bin/git',
  flutter: process.env.RIFT_FLUTTER ?? 'flutter',
  /** React Native / Expo CLIs run through the project's own node_modules. */
  npx: process.env.RIFT_NPX ?? 'npx',
  xcodebuild: '/usr/bin/xcodebuild',
  idbCompanion: process.env.RIFT_IDB_COMPANION ?? '/opt/homebrew/bin/idb_companion',
  tailscale: process.env.RIFT_TAILSCALE ?? 'tailscale',
  /** Web preview: Rift's own headless Chrome, and ffmpeg to encode its frames to H.264. */
  chrome: process.env.RIFT_CHROME ?? '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
  ffmpeg: process.env.RIFT_FFMPEG ?? 'ffmpeg',
};

/**
 * launchd starts us with a minimal PATH; make sure the usual developer locations are present so
 * `flutter`, `brew` tools, CocoaPods etc. resolve the same way they do in a terminal.
 */
export function toolEnv(): NodeJS.ProcessEnv {
  const extra = [
    '/opt/homebrew/bin',
    '/usr/local/bin',
    join(homedir(), '.local/bin'),
    join(homedir(), 'Development/flutter/bin'),
    join(ANDROID_HOME, 'platform-tools'),
    '/Applications/Tailscale.app/Contents/MacOS',
  ];
  const path = [...new Set([...(process.env.PATH ?? '').split(':'), ...extra])].filter(Boolean).join(':');
  // Gradle needs a JDK; Android Studio bundles one that terminals usually pick up via JAVA_HOME.
  const jbr = '/Applications/Android Studio.app/Contents/jbr/Contents/Home';
  const JAVA_HOME = process.env.JAVA_HOME ?? (existsSync(jbr) ? jbr : undefined);
  // The Mac app's bundled tailscale binary only acts as a CLI when TERM is set; launchd sets none,
  // so without this it tries to start the GUI and every `tailscale` call fails.
  const TERM = process.env.TERM ?? 'dumb';
  return { ...process.env, PATH: path, TERM, ANDROID_HOME, ...(JAVA_HOME ? { JAVA_HOME } : {}) };
}
