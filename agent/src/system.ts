import { spawn, type ChildProcess } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { query } from '@anthropic-ai/claude-agent-sdk';
import { IS_MAC, run, TOOLS } from './proc.js';
import { subscriptionEnv } from './sessions.js';
import { claudeExecOption } from './claudeBin.js';

let caffeinate: ChildProcess | undefined;

/**
 * Keeps the Mac from idle-sleeping while the agent runs (display may sleep and the screen may
 * lock). `-w` ties the assertion to our pid. Closing a MacBook lid still sleeps it.
 */
export function holdPowerAssertion(): void {
  if (caffeinate || !IS_MAC) return;
  caffeinate = spawn('/usr/bin/caffeinate', ['-i', '-s', '-w', String(process.pid)], { stdio: 'ignore' });
  caffeinate.unref();
}

/**
 * Free Apple signing expires after 7 days. scripts/reinstall-ios.sh writes the provisioning
 * profile's expiry to ~/.rift/app-expiry; we remind the phone a day before.
 */
export function watchAppExpiry(riftDir: string, notify: (title: string, body: string) => void): void {
  let remindedFor = '';
  const check = () => {
    try {
      const raw = readFileSync(join(riftDir, 'app-expiry'), 'utf8').trim();
      const exp = new Date(raw).getTime();
      if (!Number.isFinite(exp) || remindedFor === raw) return;
      const left = exp - Date.now();
      if (left < 24 * 3600_000) {
        remindedFor = raw;
        notify(left > 0 ? 'Rift app expires soon' : 'Rift app has expired', 'Reinstall at home: run scripts/reinstall-ios.sh on your Mac (same Wi-Fi or cable)');
      }
    } catch {
      /* no expiry file yet */
    }
  };
  check();
  setInterval(check, 3 * 3600_000).unref();
}

export interface AccountSummary {
  subscriptionType?: string;
  apiProvider?: string;
  apiKeySource?: string;
  email?: string;
  ok: boolean;
  error?: string;
}

/** Reads the logged-in account without sending a prompt (zero tokens). */
export async function readAccount(cwd: string): Promise<AccountSummary> {
  // eslint-disable-next-line require-yield
  async function* idle() {
    await new Promise(() => {});
  }
  const q = query({ prompt: idle() as any, options: { ...claudeExecOption(), cwd, env: subscriptionEnv() } });
  try {
    const info: any = await Promise.race([
      q.accountInfo(),
      new Promise((_, rej) => setTimeout(() => rej(new Error('timeout reading account')), 60_000)),
    ]);
    const usingKey = info.apiKeySource && !['none', 'oauth'].includes(info.apiKeySource);
    return {
      subscriptionType: info.subscriptionType,
      apiProvider: info.apiProvider,
      apiKeySource: info.apiKeySource,
      email: info.email ? maskEmail(info.email) : undefined,
      ok: info.apiProvider === 'firstParty' && !usingKey && !!info.subscriptionType,
      error: usingKey ? `Using ${info.apiKeySource}, not the subscription login` : !info.subscriptionType ? 'Not logged in to a Claude subscription (run `claude` once and /login)' : undefined,
    };
  } catch (e) {
    return { ok: false, error: (e as Error).message };
  } finally {
    q.close();
  }
}

export function maskEmail(e: string): string {
  const [user, domain] = e.split('@');
  if (!domain) return '***';
  return `${user.slice(0, 2)}***@${domain}`;
}

export interface TailscaleInfo {
  running: boolean;
  dnsName?: string;
  ip?: string;
  loginName?: string;
}

export async function tailscaleInfo(): Promise<TailscaleInfo> {
  const r = await run(TOOLS.tailscale, ['status', '--json']).catch(() => undefined);
  if (!r || r.code !== 0) return { running: false };
  try {
    const j = JSON.parse(r.stdout);
    const self = j.Self ?? {};
    const user = j.User?.[self.UserID];
    return {
      running: j.BackendState === 'Running',
      dnsName: String(self.DNSName ?? '').replace(/\.$/, '') || undefined,
      ip: (self.TailscaleIPs ?? []).find((x: string) => x.startsWith('100.')),
      loginName: user?.LoginName,
    };
  } catch {
    return { running: false };
  }
}
