#!/usr/bin/env node
import { request } from 'node:http';
import { existsSync, readFileSync } from 'node:fs';
import { createHash } from 'node:crypto';
import { homedir } from 'node:os';
import { join } from 'node:path';
import qrcode from 'qrcode-terminal';
import { adminEndpoint, loadConfig, RIFT_DIR, saveConfig } from './config.js';
import { openDb } from './db.js';
import { NtfyNotifier } from './notify.js';
import { run, TOOLS } from './proc.js';
import { RiftServer, AGENT_VERSION } from './server.js';
import { stopOrphanCompanions } from './stream/idbOrphans.js';
import { SCRCPY_JAR, SCRCPY_JAR_SHA256 } from './stream/scrcpySource.js';
import { keepServeOn, setupSteps } from './setup.js';
import { holdPowerAssertion, readAccount, tailscaleInfo, watchAppExpiry } from './system.js';

const ADMIN = adminEndpoint();
const NOT_RUNNING = 'The Rift agent is not running (start it with `rift serve`, or open VS Code with the Rift extension).';

function admin<T = any>(path: string, body: unknown = {}): Promise<T> {
  return new Promise((resolve, reject) => {
    const req = request({ socketPath: ADMIN, path, method: 'POST', headers: { 'content-type': 'application/json' } }, (res) => {
      let b = '';
      res.on('data', (c) => (b += c));
      res.on('end', () => {
        try {
          const data = JSON.parse(b || '{}');
          if (res.statusCode !== 200) reject(new Error(data.error ?? `HTTP ${res.statusCode}`));
          else resolve(data);
        } catch (e) {
          reject(e);
        }
      });
    });
    req.on('error', (e: NodeJS.ErrnoException) => reject(e.code === 'ENOENT' || e.code === 'ECONNREFUSED' ? new Error(NOT_RUNNING) : e));
    req.end(JSON.stringify(body));
  });
}

async function serve(): Promise<void> {
  const cfg = loadConfig();
  const db = openDb();
  const notifier = new NtfyNotifier(cfg);
  const server = new RiftServer(db, cfg, notifier);
  await server.listen();
  holdPowerAssertion();
  void stopOrphanCompanions()
    .then((n) => n && console.log(`[idb] stopped ${n} companion(s) left by an earlier agent`))
    .catch((e) => console.error('[idb] orphan cleanup failed:', (e as Error).message));
  watchAppExpiry(RIFT_DIR, (title, body) => void notifier.send({ title, body, tags: ['hourglass'], priority: 4 }));
  console.log(`[rift] agent ${AGENT_VERSION} listening on 127.0.0.1:${cfg.port} (expose with: tailscale serve --bg ${cfg.port})`);
  // Tailscale may still be starting at login: try again for a few minutes until Serve is settled.
  void (async () => {
    for (let i = 0; i < 10; i++) {
      const r = await keepServeOn(cfg).catch(() => 'failed' as const);
      if (r === 'restored') console.log('[rift] turned tailscale serve back on');
      if (r === 'ok' || r === 'restored' || (r === 'skipped' && !cfg.manageServe)) return;
      await new Promise((res) => setTimeout(res, 30_000));
    }
  })();
  const stop = async () => {
    console.log('[rift] shutting down');
    await server.close();
    process.exit(0);
  };
  process.on('SIGTERM', stop);
  process.on('SIGINT', stop);
}

async function pair(): Promise<void> {
  const cfg = loadConfig();
  const { url, host } = await admin<{ url: string; host: string }>('/pair-link');
  console.log('\nScan with the Rift app on your phone (Tailscale must be on there too):\n');
  qrcode.generate(url, { small: true });
  console.log(`\nHost: ${host}\nThe code works once and expires in 5 minutes.`);
  console.log(`\nNotifications: in the ntfy app, subscribe to topic "${cfg.ntfyTopic}" (server ${cfg.ntfyServer}).`);
}

async function devices(): Promise<void> {
  const list = await admin<any[]>('/devices');
  if (!list.length) return console.log('No paired phones.');
  for (const d of list) {
    console.log(`${d.id.slice(0, 8)}  ${d.revoked ? 'REVOKED' : 'active '}  ${d.name}  paired ${new Date(d.created_at).toLocaleString()}  last seen ${d.last_seen ? new Date(d.last_seen).toLocaleString() : 'never'}`);
  }
}

type Check = { name: string; ok: boolean; detail: string; fix?: string };

async function doctor(full: boolean): Promise<number> {
  const checks: Check[] = [];
  const add = (c: Check) => {
    checks.push(c);
    console.log(`${c.ok ? '✓' : '✗'} ${c.name}: ${c.detail}${!c.ok && c.fix ? `\n    fix: ${c.fix}` : ''}`);
  };
  const cfg = loadConfig();

  // Connectivity (default)
  const ts = await tailscaleInfo();
  add({ name: 'Tailscale', ok: ts.running, detail: ts.running ? `${ts.dnsName} (${ts.ip})` : 'not running / not installed', fix: 'Install the Tailscale macOS app, log in, and enable its CLI (Tailscale menu → Settings → CLI integration)' });
  if (ts.running) {
    const serve = await run(TOOLS.tailscale, ['serve', 'status', '--json']).catch(() => undefined);
    const ok = !!serve && serve.stdout.includes(`127.0.0.1:${cfg.port}`);
    add({ name: 'tailscale serve', ok, detail: ok ? `https://${ts.dnsName} → 127.0.0.1:${cfg.port}` : 'not configured', fix: `tailscale serve --bg ${cfg.port}` });
  }
  const health = await fetch(`http://127.0.0.1:${cfg.port}/healthz`).then((r) => r.json()).catch(() => undefined);
  add({ name: 'Rift agent', ok: !!health?.ok, detail: health?.ok ? `running v${health.version}` : 'not responding', fix: 'scripts/setup.sh (installs the LaunchAgent) or `rift serve`' });
  if (ts.running && ts.dnsName && health?.ok) {
    const remote = await fetch(`https://${ts.dnsName}/healthz`, { signal: AbortSignal.timeout(8000) }).then((r) => r.json()).catch(() => undefined);
    add({ name: 'Reachable over tailnet', ok: !!remote?.ok, detail: remote?.ok ? `https://${ts.dnsName}/healthz` : 'HTTPS via tailscale serve failed', fix: 'Enable HTTPS certificates for your tailnet: login.tailscale.com/admin/dns → HTTPS Certificates' });
  }
  const pm = await run('/usr/bin/pmset', ['-g']).catch(() => undefined);
  const sleep = /^\s*sleep\s+(\d+)/m.exec(pm?.stdout ?? '')?.[1];
  add({ name: 'Mac sleep', ok: true, detail: `system sleep ${sleep === '0' ? 'off' : `after ${sleep} min`} — the agent holds a keep-awake assertion; keep a MacBook lid open (or on power with an external display)` });

  if (full) {
    const node = process.versions.node;
    add({ name: 'Node', ok: Number(node.split('.')[0]) >= 22, detail: node, fix: 'brew install node' });
    const flutter = await run(TOOLS.flutter, ['--version']).catch(() => undefined);
    add({ name: 'Flutter', ok: flutter?.code === 0, detail: flutter?.stdout.split('\n')[0] ?? 'not found', fix: 'Install Flutter and put it on PATH' });
    const xcode = await run('/usr/bin/xcodebuild', ['-version']).catch(() => undefined);
    add({ name: 'Xcode', ok: xcode?.code === 0, detail: xcode?.stdout.split('\n')[0] ?? 'not found', fix: 'Install Xcode from the App Store' });
    add({ name: 'adb', ok: existsSync(TOOLS.adb), detail: TOOLS.adb, fix: 'Install Android SDK platform-tools (Android Studio → SDK Manager)' });
    add({ name: 'Android emulator', ok: existsSync(TOOLS.emulator), detail: TOOLS.emulator, fix: 'Install the Android Emulator package (SDK Manager)' });
    const idb = await run(TOOLS.idbCompanion, ['--version']).catch(() => undefined);
    add({ name: 'idb_companion', ok: !!idb, detail: idb ? 'installed' : 'missing', fix: 'brew tap facebook/fb && brew trust --formula facebook/fb/idb-companion && brew install idb-companion' });
    const jarOk = existsSync(SCRCPY_JAR) && createHash('sha256').update(readFileSync(SCRCPY_JAR)).digest('hex') === SCRCPY_JAR_SHA256;
    add({ name: 'scrcpy-server', ok: jarOk, detail: jarOk ? 'v5.0.1, checksum OK' : 'missing or checksum mismatch', fix: 'scripts/setup.sh --install' });
    // Web preview (optional: only needed when the preview mode is Web or Both, so never a failure).
    const chrome = existsSync(TOOLS.chrome);
    add({ name: 'Chrome (web preview)', ok: true, detail: chrome ? 'installed' : 'not found — optional, needed for the web preview (or set RIFT_CHROME)' });
    const ffmpeg = await run(TOOLS.ffmpeg, ['-hide_banner', '-encoders']).catch(() => undefined);
    const vt = !!ffmpeg?.stdout.includes('h264_videotoolbox');
    add({ name: 'ffmpeg (web preview)', ok: true, detail: ffmpeg ? `installed${vt ? ', VideoToolbox H.264' : ', software H.264'}` : 'not found — optional, needed for the web preview: brew install ffmpeg' });
    const acct = await readAccount(process.cwd());
    add({ name: 'Claude login', ok: acct.ok, detail: acct.ok ? `${acct.subscriptionType} (${acct.email ?? 'account'}) via subscription, no API key` : (acct.error ?? 'unknown'), fix: 'Run `claude` once and use /login with your Claude account' });
    const envKey = !!process.env.ANTHROPIC_API_KEY;
    add({ name: 'No API key in environment', ok: true, detail: envKey ? 'ANTHROPIC_API_KEY is set in your shell — Rift strips it for Claude sessions' : 'none set' });
    const claudeJson = join(homedir(), '.claude.json');
    const hasOauth = existsSync(claudeJson) && 'oauthAccount' in JSON.parse(readFileSync(claudeJson, 'utf8'));
    add({ name: 'Claude Code OAuth account', ok: hasOauth, detail: hasOauth ? 'present' : 'missing', fix: 'Run `claude` and /login' });
    console.log('\nReminder: keep "extra usage" turned off in claude.ai settings if you never want to pay beyond your plan.');
  }
  return checks.every((c) => c.ok) ? 0 : 1;
}

async function main(): Promise<void> {
  const [cmd = 'serve', ...rest] = process.argv.slice(2);
  switch (cmd) {
    case 'serve':
      return serve();
    case 'pair':
      return pair();
    case 'devices':
      return devices();
    case 'revoke': {
      if (!rest[0]) throw new Error('usage: rift revoke <device-id-prefix>');
      const r = await admin('/revoke', { id: rest[0] });
      return console.log(`Revoked ${r.revoked} device(s).`);
    }
    case 'status':
      return console.log(JSON.stringify(await admin('/status'), null, 2));
    case 'quota': {
      if (rest[0] === 'clear') return console.log(await admin('/quota/clear'));
      if (rest[0] === 'simulate') {
        const resetsAt = Math.floor(Date.now() / 1000) + Number(rest[1] ?? 120);
        return console.log(await admin('/quota/simulate', { status: 'rejected', resetsAt, rateLimitType: 'five_hour' }));
      }
      return console.log(JSON.stringify(await admin('/quota'), null, 2));
    }
    case 'setup': {
      const json = rest.includes('--json');
      let pending = 0;
      for await (const step of setupSteps(loadConfig(), { fix: rest.includes('--fix'), skipAccount: rest.includes('--skip-account'), resetServe: rest.includes('--reset-serve') })) {
        if (step.status === 'action' || step.status === 'waiting') pending++;
        if (json) console.log(JSON.stringify(step));
        else console.log(`${{ ok: '✓', action: '✗', waiting: '…', optional: '○', skipped: '-' }[step.status]} ${step.message}${step.url ? `\n    ${step.url}` : ''}`);
      }
      process.exitCode = pending ? 1 : 0;
      return;
    }
    case 'preview-check': {
      // rift preview-check [--json] <web|android|ios> [deviceId] [--boot]
      const args = rest.filter((a) => !a.startsWith('--'));
      const r = await admin('/preview-check', { target: args[0] ?? 'web', deviceId: args[1], boot: rest.includes('--boot') });
      if (rest.includes('--json')) console.log(JSON.stringify(r));
      else console.log(`${r.ok ? '✓' : '✗'} ${r.target} preview${r.device ? ` (${r.device})` : ''}: ${r.ok ? `${r.frames} frames, ${r.kb} KB over WebRTC, ${r.width}×${r.height}, started in ${r.startMs} ms` : r.error}${r.ok && r.error ? `\n  note: ${r.error}` : ''}`);
      process.exitCode = r.ok ? 0 : 1;
      return;
    }
    case 'doctor':
      process.exitCode = await doctor(rest.includes('--full'));
      return;
    case 'config': {
      const cfg = loadConfig();
      if (rest[0] === 'set' && rest[1]) {
        (cfg as any)[rest[1]] = rest[2] === 'true' ? true : rest[2] === 'false' ? false : rest[2];
        saveConfig(cfg);
      }
      return console.log(JSON.stringify(cfg, null, 2));
    }
    default:
      console.log('usage: rift [serve|setup [--json] [--fix [--reset-serve]]|preview-check [--json] <web|android|ios> [device] [--boot]|pair|devices|revoke <id>|status|quota [clear|simulate <secs>]|doctor [--full]|config [set <key> <value>]]');
      process.exitCode = 2;
  }
}

main().catch((e) => {
  console.error(e.message ?? e);
  process.exit(1);
});
