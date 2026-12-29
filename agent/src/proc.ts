import { execFile, spawn, type ChildProcess, type ExecFileOptions, type SpawnOptions } from 'node:child_process';
import { existsSync } from 'node:fs';
import { homedir } from 'node:os';
import type { Readable } from 'node:stream';
import { delimiter, dirname, extname, isAbsolute, join } from 'node:path';

export const IS_WIN = process.platform === 'win32';
export const IS_MAC = process.platform === 'darwin';

export interface RunResult {
  stdout: string;
  stderr: string;
  code: number;
}

/** Characters cmd.exe would interpret even inside our quoting. Arguments containing them are refused. */
const CMD_UNSAFE = /[%^&|<>"!\r\n]/;

/** Finds `cmd` on PATH the way Windows does (PATHEXT), so `flutter` resolves to `flutter.bat`. */
function whichWin(cmd: string, env: NodeJS.ProcessEnv): string | undefined {
  const exts = extname(cmd) ? [''] : (env.PATHEXT ?? '.COM;.EXE;.BAT;.CMD').split(';').map((e) => e.toLowerCase());
  const dirs = isAbsolute(cmd) || cmd.includes('\\') || cmd.includes('/') ? [''] : (env.PATH ?? env.Path ?? '').split(delimiter);
  for (const d of dirs) for (const e of exts) {
    const p = d ? join(d, cmd + e) : cmd + e;
    if (existsSync(p)) return p;
  }
  return undefined;
}

/**
 * Turns (cmd, args) into something `execFile`/`spawn` can start without a shell. On macOS/Linux it
 * is the identity. On Windows, `.cmd`/`.bat` launchers (flutter, npm, gradlew) can only run through
 * cmd.exe: this is the single place Rift does that, and only after refusing any argument that
 * cmd.exe could interpret, so arguments still cannot inject commands.
 */
export function resolveCmd(cmd: string, args: string[], env: NodeJS.ProcessEnv = toolEnv(), win = IS_WIN): { file: string; args: string[]; verbatim: boolean } {
  if (!win) return { file: cmd, args, verbatim: false };
  const found = whichWin(cmd, env) ?? cmd;
  if (!/\.(cmd|bat)$/i.test(found)) return { file: found, args, verbatim: false };
  // npx/npm: run their JS entry with node directly instead of the .cmd shim.
  const base = found.toLowerCase().replace(/\\/g, '/').split('/').pop();
  if (base === 'npx.cmd' || base === 'npm.cmd') {
    const cli = join(dirname(found), 'node_modules', 'npm', 'bin', base === 'npx.cmd' ? 'npx-cli.js' : 'npm-cli.js');
    if (existsSync(cli)) return { file: process.execPath, args: [cli, ...args], verbatim: false };
  }
  for (const a of [found, ...args]) {
    if (CMD_UNSAFE.test(a)) throw new Error(`Refusing to pass ${JSON.stringify(a)} through cmd.exe`);
  }
  const q = (s: string) => (s === '' || /[\s()]/.test(s) ? `"${s}"` : s);
  const line = [found, ...args].map(q).join(' ');
  return { file: env.ComSpec ?? 'cmd.exe', args: ['/d', '/s', '/c', `"${line}"`], verbatim: true };
}

/** spawn() for developer tools: resolves Windows launchers via resolveCmd and hides console windows. */
export function spawnTool(cmd: string, args: string[], opts: SpawnOptions = {}): ChildProcess {
  const r = resolveCmd(cmd, args, opts.env ?? toolEnv());
  return spawn(r.file, r.args, { env: toolEnv(), windowsHide: true, ...opts, windowsVerbatimArguments: r.verbatim });
}

/**
 * Stops a process and everything it started. On Windows signals only end the direct child (and
 * `flutter run`, gradle or metro leave their workers behind), so this uses `taskkill /T`.
 */
export function killTree(child: ChildProcess | undefined | null, signal: NodeJS.Signals = 'SIGTERM'): void {
  if (!child || child.exitCode !== null || child.signalCode !== null) return;
  if (IS_WIN && child.pid) {
    execFile('taskkill', ['/pid', String(child.pid), '/T', '/F'], { windowsHide: true }, () => undefined);
  } else {
    child.kill(signal);
  }
}

/**
 * Stops a child and waits until it is really gone: `killTree`, then SIGKILL if it is still running
 * after `graceMs`. Gives up waiting shortly after the SIGKILL so a caller can never hang on it.
 */
export async function stopChild(child: ChildProcess | undefined | null, graceMs = 2000): Promise<void> {
  if (!child?.pid || child.exitCode !== null || child.signalCode !== null) return;
  await new Promise<void>((resolve) => {
    const force = setTimeout(() => killTree(child, 'SIGKILL'), graceMs);
    const giveUp = setTimeout(resolve, graceMs + 2000);
    child.once('exit', () => {
      clearTimeout(force);
      clearTimeout(giveUp);
      resolve();
    });
    killTree(child);
  });
}

/** Signals a process started with `detached: true` and everything in its process group. */
export function killGroup(pid: number, signal: NodeJS.Signals): void {
  if (IS_WIN) {
    // No process groups on Windows: taskkill /T walks the tree (npm → node → vite …).
    execFile('taskkill', ['/pid', String(pid), '/T', '/F'], { windowsHide: true }, () => undefined);
    return;
  }
  try {
    process.kill(-pid, signal);
  } catch {
    try {
      process.kill(pid, signal);
    } catch {
      /* already gone */
    }
  }
}

/** Calls `onLine` for each line of a stream (\n, \r\n or \r). Very long unfinished lines are cut at 64 KB. */
export function readLines(stream: Readable, onLine: (line: string) => void): void {
  let buf = '';
  stream.setEncoding('utf8');
  stream.on('data', (chunk: string) => {
    buf += chunk;
    let nl: number;
    while ((nl = buf.search(/\r?\n|\r/)) >= 0) {
      const line = buf.slice(0, nl);
      buf = buf.slice(nl + (buf[nl] === '\r' && buf[nl + 1] === '\n' ? 2 : 1));
      onLine(line);
    }
    if (buf.length > 64 * 1024) {
      onLine(buf);
      buf = '';
    }
  });
  // Output that didn't end with a newline (`printf done`).
  stream.on('end', () => {
    if (buf) onLine(buf);
    buf = '';
  });
}

/** Runs a binary with an argument array (never a shell string). Resolves even on non-zero exit. */
export function run(cmd: string, args: string[], opts: ExecFileOptions & { input?: string } = {}): Promise<RunResult> {
  return new Promise((resolve, reject) => {
    let r: ReturnType<typeof resolveCmd>;
    try {
      r = resolveCmd(cmd, args, opts.env ?? toolEnv());
    } catch (e) {
      return reject(e);
    }
    const child = execFile(
      r.file,
      r.args,
      { maxBuffer: 64 * 1024 * 1024, encoding: 'utf8', env: toolEnv(), windowsHide: true, ...opts, windowsVerbatimArguments: r.verbatim },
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
    execFile(cmd, args, { maxBuffer: 64 * 1024 * 1024, encoding: 'buffer', env: toolEnv(), timeout, windowsHide: true }, (err, stdout, stderr) => {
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

const LOCALAPPDATA = process.env.LOCALAPPDATA ?? join(homedir(), 'AppData', 'Local');
const PROGRAM_FILES = process.env.ProgramFiles ?? 'C:\\Program Files';
const PROGRAM_FILES_X86 = process.env['ProgramFiles(x86)'] ?? 'C:\\Program Files (x86)';

const ANDROID_HOME =
  process.env.ANDROID_HOME ??
  process.env.ANDROID_SDK_ROOT ??
  (IS_WIN ? join(LOCALAPPDATA, 'Android', 'Sdk') : IS_MAC ? join(homedir(), 'Library/Android/sdk') : join(homedir(), 'Android/Sdk'));
const EXE = IS_WIN ? '.exe' : '';

/** First existing path, else the first candidate (so error messages still name a sensible path). */
const firstExisting = (paths: string[]) => paths.find((p) => existsSync(p)) ?? paths[0];

function defaultBrowser(): string {
  if (IS_WIN) {
    const chrome = join('Google', 'Chrome', 'Application', 'chrome.exe');
    const edge = join('Microsoft', 'Edge', 'Application', 'msedge.exe');
    // Edge is Chromium with the same DevTools pipe and ships with every Windows install.
    return firstExisting([PROGRAM_FILES, PROGRAM_FILES_X86, LOCALAPPDATA].map((d) => join(d, chrome)).concat([PROGRAM_FILES_X86, PROGRAM_FILES].map((d) => join(d, edge))));
  }
  if (IS_MAC) return '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';
  return firstExisting(['/usr/bin/google-chrome', '/usr/bin/google-chrome-stable', '/usr/bin/chromium', '/usr/bin/chromium-browser']);
}

export const TOOLS = {
  adb: join(ANDROID_HOME, 'platform-tools', `adb${EXE}`),
  // The modern emulator lives in $ANDROID_HOME/emulator, not the deprecated tools/emulator.
  emulator: join(ANDROID_HOME, 'emulator', `emulator${EXE}`),
  xcrun: '/usr/bin/xcrun',
  git: IS_MAC ? '/usr/bin/git' : 'git',
  flutter: process.env.RIFT_FLUTTER ?? 'flutter',
  /** React Native / Expo CLIs run through the project's own node_modules. */
  npx: process.env.RIFT_NPX ?? 'npx',
  xcodebuild: '/usr/bin/xcodebuild',
  idbCompanion: process.env.RIFT_IDB_COMPANION ?? '/opt/homebrew/bin/idb_companion',
  tailscale: process.env.RIFT_TAILSCALE ?? (IS_WIN ? firstExisting([join(PROGRAM_FILES, 'Tailscale', 'tailscale.exe'), 'tailscale']) : 'tailscale'),
  /** Web preview: Rift's own headless Chrome (or Edge on Windows), and ffmpeg to encode its frames to H.264. */
  chrome: process.env.RIFT_CHROME ?? defaultBrowser(),
  ffmpeg: process.env.RIFT_FFMPEG ?? 'ffmpeg',
};

/**
 * launchd / the Windows logon task start us with a minimal PATH; make sure the usual developer
 * locations are present so `flutter`, `brew` tools, CocoaPods etc. resolve as in a terminal.
 */
export function toolEnv(): NodeJS.ProcessEnv {
  const extra = IS_WIN
    ? [
        join(homedir(), '.local', 'bin'),
        join(homedir(), 'flutter', 'bin'),
        join(homedir(), 'dev', 'flutter', 'bin'),
        'C:\\src\\flutter\\bin',
        join(ANDROID_HOME, 'platform-tools'),
        join(PROGRAM_FILES, 'Tailscale'),
        join(PROGRAM_FILES, 'Git', 'cmd'),
        join(PROGRAM_FILES, 'nodejs'),
        join(LOCALAPPDATA, 'Microsoft', 'WinGet', 'Links'),
      ]
    : [
        '/opt/homebrew/bin',
        '/usr/local/bin',
        join(homedir(), '.local/bin'),
        join(homedir(), 'Development/flutter/bin'),
        join(ANDROID_HOME, 'platform-tools'),
        '/Applications/Tailscale.app/Contents/MacOS',
      ];
  // Windows env names are case-insensitive but Node keeps the original spelling ("Path").
  const pathKey = IS_WIN ? (Object.keys(process.env).find((k) => k.toUpperCase() === 'PATH') ?? 'Path') : 'PATH';
  const path = [...new Set([...(process.env[pathKey] ?? '').split(delimiter), ...extra])].filter(Boolean).join(delimiter);
  // Gradle needs a JDK; Android Studio bundles one that terminals usually pick up via JAVA_HOME.
  const jbr = IS_WIN
    ? join(PROGRAM_FILES, 'Android', 'Android Studio', 'jbr')
    : IS_MAC
      ? '/Applications/Android Studio.app/Contents/jbr/Contents/Home'
      : '/opt/android-studio/jbr';
  // The Mac app's bundled tailscale binary only acts as a CLI when TERM is set; launchd sets none,
  // so without this it tries to start the GUI and every `tailscale` call fails.
  const TERM = process.env.TERM ?? 'dumb';
  const JAVA_HOME = process.env.JAVA_HOME ?? (existsSync(jbr) ? jbr : undefined);
  return { ...process.env, [pathKey]: path, TERM, ANDROID_HOME, ...(JAVA_HOME ? { JAVA_HOME } : {}) };
}
