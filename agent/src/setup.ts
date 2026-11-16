import { existsSync } from 'node:fs';
import { delimiter, dirname, join } from 'node:path';
import { claudeExecutable, userClaude } from './claudeBin.js';
import type { RiftConfig } from './config.js';
import { IS_MAC, IS_WIN, run, toolEnv, TOOLS } from './proc.js';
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
  /** Machine-readable detail for the VS Code walkthrough, e.g. `serve-conflict`. */
  code?: string;
}

const URLS = {
  claude: 'https://docs.claude.com/en/docs/claude-code/setup',
  gitWin: 'https://git-scm.com/downloads/win',
  tailscale: IS_WIN ? 'https://tailscale.com/download/windows' : IS_MAC ? 'https://tailscale.com/download/mac' : 'https://tailscale.com/download/linux',
  https: 'https://login.tailscale.com/admin/dns',
  androidStudio: 'https://developer.android.com/studio',
  ffmpeg: 'https://ffmpeg.org/download.html',
};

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
  const claude = claudeExecutable() ?? userClaude();
  const bundledSdk = !claudeExecutable() && !userClaude();
  if (!claude && !bundledSdk) {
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
  const installed = (await run(TOOLS.tailscale, ['version']).catch(() => undefined))?.code === 0;
  if (!installed) {
    yield { step: 'tailscale.installed', status: 'action', message: 'Install Tailscale on this computer', url: URLS.tailscale };
    for (const s of ['tailscale.running', 'tailscale.serve', 'https']) yield { step: s, status: 'skipped', message: 'Needs Tailscale' };
  } else {
    yield { step: 'tailscale.installed', status: 'ok', message: 'Tailscale is installed' };
    const ts = await tailscaleInfo();
    if (!ts.running || !ts.dnsName) {
      yield { step: 'tailscale.running', status: 'action', message: 'Open Tailscale and sign in' };
      for (const s of ['tailscale.serve', 'https']) yield { step: s, status: 'skipped', message: 'Needs Tailscale signed in' };
    } else {
      yield { step: 'tailscale.running', status: 'ok', message: `Signed in as ${ts.loginName ?? 'your account'} (${ts.dnsName})` };
      yield await serveStep(cfg, ts.dnsName, !!opts.fix, !!opts.resetServe);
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
            : { step: 'https', status: 'waiting', message: 'Waiting for HTTPS (the first certificate can take a minute). If it stays here, turn on HTTPS Certificates in the Tailscale admin console.', url: URLS.https };
      }
    }
  }

  // Optional tools.
  const ffmpeg = (await run(TOOLS.ffmpeg, ['-version']).catch(() => undefined))?.code === 0;
  yield ffmpeg ? { step: 'ffmpeg', status: 'ok', message: 'ffmpeg is installed' } : { step: 'ffmpeg', status: 'optional', message: 'Install ffmpeg for the web preview', url: URLS.ffmpeg };
  yield existsSync(TOOLS.chrome)
    ? { step: 'browser', status: 'ok', message: 'A Chromium browser is installed for the web preview' }
    : { step: 'browser', status: 'optional', message: 'Install Google Chrome for the web preview' };
  yield existsSync(TOOLS.adb) && existsSync(TOOLS.emulator)
    ? { step: 'android', status: 'ok', message: 'Android SDK and emulator found' }
    : { step: 'android', status: 'optional', message: 'Install Android Studio and create an emulator to preview Android apps', url: URLS.androidStudio };
}

/** What `tailscale serve` does with HTTPS on 443: proxies to the agent, something else, or nothing. */
async function serveState(dnsName: string, port: number): Promise<'ours' | 'other' | 'none'> {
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
  if (!fix) return state === 'other' ? conflict : { step: 'tailscale.serve', status: 'action', message: 'Turn on secure access for your phone (tailscale serve)' };
  if (state === 'other') return conflict;
  // When Serve isn't enabled for the tailnet yet, the CLI prints an approval link and waits.
  const r = await run(TOOLS.tailscale, ['serve', '--bg', String(cfg.port)], { timeout: 20_000 }).catch(() => undefined);
  state = await serveState(dnsName, cfg.port);
  if (state === 'ours') return ok;
  const url = /https:\/\/login\.tailscale\.com\/\S+/.exec(`${r?.stdout ?? ''}\n${r?.stderr ?? ''}`)?.[0];
  if (url) return { step: 'tailscale.serve', status: 'action', message: 'Approve Tailscale Serve for your tailnet, then come back', url };
  if (state === 'other') return conflict;
  return { step: 'tailscale.serve', status: 'action', message: `Could not turn on tailscale serve: ${(r?.stderr || r?.stdout || 'no output').trim().split('\n').pop()}` };
}
