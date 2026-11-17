import { createHash } from 'node:crypto';
import { existsSync, readFileSync } from 'node:fs';
import { delimiter, dirname, join } from 'node:path';
import { claudeAvailable, claudeExecutable } from './claudeBin.js';
import { saveConfig, type RiftConfig } from './config.js';
import { listAndroid, listIos } from './devices.js';
import { IS_MAC, IS_WIN, run, toolEnv, TOOLS, type RunResult } from './proc.js';
import { SCRCPY_JAR, SCRCPY_JAR_SHA256, SCRCPY_VERSION } from './stream/scrcpySource.js';
import { readAccount, tailscaleInfo } from './system.js';

/**
 * One setup check. `ok` done; `action` the user has to do something (`url` / `message` say what);
 * `waiting` Rift is working on it; `optional` only needed for some features; `skipped` depends on
 * an earlier step.
 */
export interface SetupStep {
  step: string;
  status: 'ok' | 'action' | 'waiting' | 'optional' | 'skipped';
  message: string;
  url?: string;
  /** Machine-readable detail for the setup UI, e.g. `serve-conflict`, `https-off`. */
  code?: string;
  /** The command Rift ran for this step and everything it printed, for the setup UI's Details panel. */
  detail?: { command: string[]; output: string };
  /** Preview target this check belongs to (`web`, `android`, `ios`). */
  preview?: 'web' | 'android' | 'ios';
}

const URLS = {
  claude: 'https://docs.claude.com/en/docs/claude-code/setup',
  gitWin: 'https://git-scm.com/downloads/win',
  tailscale: IS_WIN ? 'https://tailscale.com/download/windows' : IS_MAC ? 'https://tailscale.com/download/mac' : 'https://tailscale.com/download/linux',
  https: 'https://login.tailscale.com/admin/dns',
  androidStudio: 'https://developer.android.com/studio',
  avd: 'https://developer.android.com/studio/run/managing-avds',
  ffmpeg: 'https://ffmpeg.org/download.html',
  chrome: 'https://www.google.com/chrome/',
  xcode: 'https://apps.apple.com/app/xcode/id497799835',
  idb: 'https://fbidb.io/docs/installation',
};

/** Where the Tailscale Mac app keeps its CLI (it only works once "CLI integration" is allowed). */
const TAILSCALE_MAC_APP = '/Applications/Tailscale.app';

/**
 * Git Bash is required by Claude Code on Windows. Looks where Git for Windows installs (machine-wide,
 * per-user, 32-bit) and next to any `git.exe` on PATH (Scoop, custom folders): `<root>\cmd\git.exe`
 * or `<root>\bin\git.exe` → `<root>\bin\bash.exe`.
 */
function gitBash(): string | undefined {
  const env = process.env;
  const roots = [
    join(env.ProgramFiles ?? 'C:\\Program Files', 'Git'),
    env['ProgramFiles(x86)'] && join(env['ProgramFiles(x86)'], 'Git'),
    env.LOCALAPPDATA && join(env.LOCALAPPDATA, 'Programs', 'Git'),
    ...(Object.entries(toolEnv()).find(([k]) => k.toUpperCase() === 'PATH')?.[1] ?? '')
      .split(delimiter)
      .filter((d) => d && existsSync(join(d, 'git.exe')))
      .map((d) => dirname(d)),
  ];
  return [env.CLAUDE_CODE_GIT_BASH_PATH, ...roots.map((r) => r && join(r, 'bin', 'bash.exe'))].find((p): p is string => !!p && existsSync(p));
}

/**
 * Checks (and with `fix`, sets up what Rift may do on its own: `tailscale serve`) everything the
 * phone needs to reach this computer. Shared by `rift setup` and the VS Code walkthrough.
 */
export async function* setupSteps(cfg: RiftConfig, opts: { fix?: boolean; skipAccount?: boolean; resetServe?: boolean } = {}): AsyncGenerator<SetupStep> {
  // Claude Code itself (the user's install, where they sign in).
  if (IS_WIN) {
    const bash = gitBash();
    yield bash ? { step: 'git', status: 'ok', message: 'Git for Windows is installed' } : { step: 'git', status: 'action', message: 'Install Git for Windows (Claude Code needs Git Bash)', url: URLS.gitWin };
  }
  const claude = claudeExecutable();
  if (!claudeAvailable()) {
    yield { step: 'claude.installed', status: 'action', message: 'Install Claude Code', url: URLS.claude };
    yield { step: 'claude.login', status: 'skipped', message: 'Sign in after installing Claude Code' };
  } else {
    yield { step: 'claude.installed', status: 'ok', message: claude ? `Claude Code found (${claude})` : 'Claude Code bundled with the agent' };
    if (opts.skipAccount) {
      yield { step: 'claude.login', status: 'skipped', message: 'Not checked' };
    } else {
      const acct = await readAccount(process.cwd());
      yield acct.ok
        ? { step: 'claude.login', status: 'ok', message: `Signed in (${acct.subscriptionType} plan)` }
        : { step: 'claude.login', status: 'action', message: acct.error ?? 'Run `claude` and sign in with /login using your Claude subscription' };
    }
  }

  // The agent.
  const health = await fetch(`http://127.0.0.1:${cfg.port}/healthz`, { signal: AbortSignal.timeout(3000) })
    .then((r) => r.json() as Promise<{ ok?: boolean; version?: string }>)
    .catch(() => undefined);
  yield health?.ok ? { step: 'agent', status: 'ok', message: `Rift agent ${health.version} is running` } : { step: 'agent', status: 'action', message: 'The Rift agent is not running' };

  // Tailscale on this computer.
  const version = await run(TOOLS.tailscale, ['version'], { timeout: 15_000 }).catch((e: Error) => ({ code: -1, stdout: '', stderr: e.message }) as RunResult);
  const installed = version.code === 0;
  if (!installed) {
    yield IS_MAC && existsSync(TAILSCALE_MAC_APP)
      ? {
          step: 'tailscale.installed',
          status: 'action',
          code: 'tailscale-cli',
          message: 'Tailscale is installed but its command line does not answer. Open Tailscale, sign in, and keep it running.',
          detail: detail(TOOLS.tailscale, ['version'], version),
        }
      : { step: 'tailscale.installed', status: 'action', message: 'Install Tailscale on this computer', url: URLS.tailscale };
    for (const s of ['tailscale.running', 'tailscale.serve', 'https']) yield { step: s, status: 'skipped', message: 'Needs Tailscale' };
  } else {
    yield { step: 'tailscale.installed', status: 'ok', message: 'Tailscale is installed' };
    const ts = await tailscaleInfo();
    if (!ts.running || !ts.dnsName) {
      yield { step: 'tailscale.running', status: 'action', message: 'Open Tailscale and sign in' };
      for (const s of ['tailscale.serve', 'https']) yield { step: s, status: 'skipped', message: 'Needs Tailscale signed in' };
    } else {
      yield { step: 'tailscale.running', status: 'ok', message: `Signed in as ${ts.loginName ?? 'your account'} (${ts.dnsName})` };
      const serve = await serveStep(cfg, ts.dnsName, !!opts.fix, !!opts.resetServe);
      // Turned on (or found on) by the user's click: from now on the agent keeps it on at startup.
      if (opts.fix && serve.status === 'ok' && !cfg.manageServe) {
        cfg.manageServe = true;
        saveConfig(cfg);
      }
      yield serve;
      if (!health?.ok) {
        yield { step: 'https', status: 'skipped', message: 'Needs the agent running' };
      } else {
        let certError: string | undefined;
        const remote = await fetch(`https://${ts.dnsName}/healthz`, { signal: AbortSignal.timeout(10_000) })
          .then((r) => r.json() as Promise<{ ok?: boolean }>)
          .catch((e) => {
            const code = String(e?.cause?.code ?? '');
            if (/CERT|SELF_SIGNED|UNABLE_TO_VERIFY/.test(code)) certError = code;
            return undefined;
          });
        yield remote?.ok
          ? { step: 'https', status: 'ok', message: `Reachable at https://${ts.dnsName}` }
          : certError
            ? { step: 'https', status: 'action', code: 'serve-conflict', message: `Something other than Tailscale Serve answers on https://${ts.dnsName} (${certError}). Reset Tailscale Serve and turn on secure access again.` }
            : { step: 'https', status: 'waiting', code: 'https-waiting', message: 'Waiting for HTTPS (the first certificate can take a minute). If it stays here, turn on HTTPS Certificates in the Tailscale admin console.', url: URLS.https };
      }
    }
  }

  // Previews. What's required follows the preview mode the user picked on the phone (unset: all optional).
  yield* previewSteps(cfg);
}

/** Tool checks for each preview target; `required` ones report `action`, the rest `optional`. */
export async function* previewSteps(cfg: RiftConfig): AsyncGenerator<SetupStep> {
  const mode = cfg.previewMode;
  const need = (t: 'web' | 'mobile') => mode === t || mode === 'both';
  const missing = (required: boolean): SetupStep['status'] => (required ? 'action' : 'optional');

  // Web: Chrome (or Edge) and ffmpeg.
  const web = need('web');
  const chrome = existsSync(TOOLS.chrome);
  yield chrome
    ? { step: 'browser', preview: 'web', status: 'ok', message: 'A Chromium browser is installed for the web preview' }
    : { step: 'browser', preview: 'web', status: missing(web), message: IS_WIN ? 'Install Google Chrome or Microsoft Edge for the web preview' : 'Install Google Chrome for the web preview', url: URLS.chrome };
  const ff = await run(TOOLS.ffmpeg, ['-hide_banner', '-encoders'], { timeout: 15_000 }).catch(() => undefined);
  if (ff?.code === 0) {
    const hw = /h264_videotoolbox|h264_nvenc|h264_qsv|h264_amf|h264_mf/.exec(ff.stdout)?.[0];
    const sw = ff.stdout.includes('libx264') || ff.stdout.includes('libopenh264');
    yield hw || sw
      ? { step: 'ffmpeg', preview: 'web', status: 'ok', message: `ffmpeg is installed (${hw ? `hardware H.264: ${hw}` : 'software H.264'})` }
      : { step: 'ffmpeg', preview: 'web', status: missing(web), message: 'ffmpeg is installed but has no H.264 encoder. Install a full build of ffmpeg.', url: URLS.ffmpeg };
  } else {
    yield { step: 'ffmpeg', preview: 'web', status: missing(web), message: 'Install ffmpeg for the web preview', url: URLS.ffmpeg };
  }

  // Android: SDK tools, an emulator image, and the scrcpy server Rift pushes to it.
  const mobile = need('mobile');
  if (!existsSync(TOOLS.adb) || !existsSync(TOOLS.emulator)) {
    yield { step: 'android', preview: 'android', status: missing(mobile), message: 'Install Android Studio (with the Android Emulator) to preview Android apps', url: URLS.androidStudio };
  } else {
    const avds = await listAndroid().catch(() => []);
    yield avds.length
      ? { step: 'android', preview: 'android', status: 'ok', message: `Android SDK found with ${avds.length} emulator${avds.length === 1 ? '' : 's'}` }
      : { step: 'android', preview: 'android', status: missing(mobile), message: 'Create an Android emulator in Android Studio (Device Manager)', url: URLS.avd };
  }
  let jarOk = false;
  try {
    jarOk = createHash('sha256').update(readFileSync(SCRCPY_JAR)).digest('hex') === SCRCPY_JAR_SHA256;
  } catch {
    /* missing */
  }
  if (!jarOk) yield { step: 'scrcpy', preview: 'android', status: missing(mobile), message: `The Android video server (scrcpy-server v${SCRCPY_VERSION}) is missing or damaged. Reinstall Rift.` };

  // iOS simulators (macOS only).
  if (IS_MAC) {
    const xcode = (await run(TOOLS.xcrun, ['simctl', 'help'], { timeout: 15_000 }).catch(() => undefined))?.code === 0;
    if (!xcode) {
      yield { step: 'ios', preview: 'ios', status: missing(mobile), message: 'Install Xcode to preview iOS apps', url: URLS.xcode };
    } else {
      const sims = await listIos().catch(() => []);
      yield sims.length
        ? { step: 'ios', preview: 'ios', status: 'ok', message: `Xcode found with ${sims.length} iOS simulator${sims.length === 1 ? '' : 's'}` }
        : { step: 'ios', preview: 'ios', status: missing(mobile), message: 'Add an iOS simulator runtime in Xcode (Settings → Components)' };
    }
    const idb = (await run(TOOLS.idbCompanion, ['--version'], { timeout: 15_000 }).catch(() => undefined)) !== undefined;
    yield idb
      ? { step: 'idb', preview: 'ios', status: 'ok', message: 'idb_companion is installed (iOS simulator video and touch)' }
      : { step: 'idb', preview: 'ios', status: missing(mobile), message: 'Install idb_companion for iOS simulator video and touch (brew install facebook/fb/idb-companion)', url: URLS.idb };
  }
}

function detail(cmd: string, args: string[], r?: { stdout: string; stderr: string; code: number }): SetupStep['detail'] {
  const out = r ? `${r.stdout}${r.stdout && r.stderr ? '\n' : ''}${r.stderr}`.trim() : '';
  return { command: [cmd, ...args], output: `${out || '(no output)'}${r && r.code !== 0 ? `\n[exit code ${r.code}]` : ''}` };
}

/**
 * Explains why `tailscale serve --bg` didn't take. Tailscale prints a login.tailscale.com link when
 * the tailnet still has to allow Serve or HTTPS certificates.
 */
export function classifyServeOutput(out: string): { code: string; message: string; url?: string } {
  const url = /https:\/\/login\.tailscale\.com\/[^\s"')]+/.exec(out)?.[0];
  if (url && (/\/f\/https\b/.test(url) || /HTTPS (certificates )?(is |are )?(not enabled|disabled)/i.test(out)))
    return { code: 'https-off', url, message: 'Turn on HTTPS Certificates for your tailnet (one click on the page that opens), then come back' };
  if (url) return { code: 'serve-approve', url, message: 'Allow Tailscale Serve for your tailnet (one click on the page that opens), then come back' };
  if (/access denied|permission denied|--operator|must be root|requires root/i.test(out))
    return { code: 'serve-permission', message: 'Tailscale refused: this user may not change Serve. Run `sudo tailscale set --operator=$USER` once, then try again.' };
  if (/CLI integration|failed to connect to local tailscale|is tailscale running|tailscaled.*not running/i.test(out))
    return { code: 'tailscale-cli', message: 'Rift cannot talk to Tailscale. Open the Tailscale app, make sure it is connected, and try again.' };
  if (!out.trim()) return { code: 'serve-timeout', message: 'Tailscale did not answer within 20 seconds. Check that Tailscale is connected and try again.' };
  return { code: 'serve-failed', message: `Could not turn on tailscale serve: ${out.trim().split('\n').pop()}` };
}

/**
 * Called when the agent starts: if the user turned on secure access through setup before, and
 * Serve has since disappeared (Tailscale reset, re-login), turn it back on. Never touches a
 * Serve configuration that points somewhere else.
 */
export async function keepServeOn(cfg: RiftConfig): Promise<'ok' | 'restored' | 'skipped' | 'failed'> {
  if (!cfg.manageServe) return 'skipped';
  const ts = await tailscaleInfo();
  if (!ts.running || !ts.dnsName) return 'skipped';
  const state = await serveState(ts.dnsName, cfg.port);
  if (state === 'ours') return 'ok';
  if (state === 'other') return 'skipped';
  await run(TOOLS.tailscale, ['serve', '--bg', String(cfg.port)], { timeout: 20_000 }).catch(() => undefined);
  return (await serveState(ts.dnsName, cfg.port)) === 'ours' ? 'restored' : 'failed';
}

/** What `tailscale serve` does with HTTPS on 443: proxies to the agent, something else, or nothing. */
export async function serveState(dnsName: string, port: number): Promise<'ours' | 'other' | 'none'> {
  const r = await run(TOOLS.tailscale, ['serve', 'status', '--json']).catch(() => undefined);
  let j: any;
  try {
    j = JSON.parse(r?.stdout || '{}') ?? {};
  } catch {
    return 'none';
  }
  const proxy = String(j.Web?.[`${dnsName}:443`]?.Handlers?.['/']?.Proxy ?? '');
  if (j.TCP?.['443']?.HTTPS && [`http://127.0.0.1:${port}`, `http://localhost:${port}`, `127.0.0.1:${port}`].includes(proxy.replace(/\/$/, ''))) return 'ours';
  return j.TCP?.['443'] || j.Web?.[`${dnsName}:443`] ? 'other' : 'none';
}

/**
 * `tailscale serve` HTTPS 443 → 127.0.0.1:port. With `fix`, turns it on and reports the approval
 * link if the tailnet needs one. Another setup on 443 (a TCP/TLS forward, a different target) is
 * only replaced with `resetServe`, which the user confirms: `tailscale serve reset` clears all of it.
 */
async function serveStep(cfg: RiftConfig, dnsName: string, fix: boolean, resetServe: boolean): Promise<SetupStep> {
  const ok: SetupStep = { step: 'tailscale.serve', status: 'ok', message: 'Secure access is on (tailscale serve)' };
  const conflict: SetupStep = {
    step: 'tailscale.serve',
    status: 'action',
    code: 'serve-conflict',
    message: 'Tailscale Serve on this computer is set up for something else. Reset it to use Rift (tailscale serve reset).',
  };
  // A confirmed reset also covers Serve that looks right but answers with the wrong certificate.
  if (fix && resetServe) await run(TOOLS.tailscale, ['serve', 'reset'], { timeout: 20_000 }).catch(() => undefined);
  let state = await serveState(dnsName, cfg.port);
  if (state === 'ours') return ok;
  // Show what Serve is doing now, so the user can see what a reset would replace.
  const statusArgs = ['serve', 'status'];
  const current = async () => detail(TOOLS.tailscale, statusArgs, await run(TOOLS.tailscale, statusArgs, { timeout: 15_000 }).catch(() => undefined));
  if (!fix) return state === 'other' ? { ...conflict, detail: await current() } : { step: 'tailscale.serve', status: 'action', message: 'Turn on secure access for your phone (tailscale serve)' };
  if (state === 'other') return { ...conflict, detail: await current() };
  // When Serve isn't enabled for the tailnet yet, the CLI prints an approval link and waits.
  const args = ['serve', '--bg', String(cfg.port)];
  const r = await run(TOOLS.tailscale, args, { timeout: 20_000 }).catch((e: Error) => ({ code: -1, stdout: '', stderr: e.message }) as RunResult);
  state = await serveState(dnsName, cfg.port);
  const d = detail(TOOLS.tailscale, args, r);
  if (state === 'ours') return { ...ok, detail: d };
  if (state === 'other') return { ...conflict, detail: d };
  const why = classifyServeOutput(`${r.stdout}\n${r.stderr}`);
  return { step: 'tailscale.serve', status: 'action', ...why, detail: d };
}
