#!/usr/bin/env node
// Builds a self-contained agent runtime for one platform (the desktop app ships it in its resources):
//   runtime/node/      Node.js for the target (node.exe on Windows, bin/node on Linux,
//                      "Rift Agent.app" on macOS so permission prompts and lists say Rift, not node)
//   runtime/agent/     dist/, production node_modules for the target, vendor/, package.json
//   runtime/THIRD_PARTY.md
// The Claude Code binary (@anthropic-ai/claude-agent-sdk-<platform>, ~350 MB) is left out: the
// agent runs the user's own `claude` install.
//
// usage: node scripts/stage-agent.mjs --target win32-x64|darwin-arm64|darwin-x64|linux-x64|linux-arm64 --out <dir>
import { execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { chmodSync, cpSync, existsSync, mkdirSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const NODE_VERSION = 'v22.23.5';
const SCRCPY_VERSION = '5.0.1';
const SCRCPY_SHA256 = '764eb6f79811d5211fe9df341120882ba9994c7a61b897d7bf3fb662e53bc536';

const here = dirname(fileURLToPath(import.meta.url));
const repo = join(here, '..');
const agentSrc = join(repo, 'agent');
const outArg = process.argv.indexOf('--out');
const out = resolve(outArg > 0 ? process.argv[outArg + 1] : join(repo, 'desktop', 'runtime'));

const target = process.argv[process.argv.indexOf('--target') + 1];
const m = /^(win32|darwin|linux)-(x64|arm64)$/.exec(target ?? '');
if (!m) {
  console.error('usage: node scripts/stage-agent.mjs --target win32-x64|darwin-arm64|darwin-x64|linux-x64|linux-arm64 [--out <dir>]');
  process.exit(2);
}
const [, os, cpu] = m;
const sh = (cmd, args, cwd) => execFileSync(cmd, args, { cwd, stdio: 'inherit' });
const sha256 = (buf) => createHash('sha256').update(buf).digest('hex');

/** Fetches with a time limit (a stalled connection otherwise hangs forever) and a few retries. */
async function download(url) {
  for (let attempt = 1; ; attempt++) {
    console.log(`[stage] downloading ${url}${attempt > 1 ? ` (attempt ${attempt})` : ''}`);
    try {
      const r = await fetch(url, { signal: AbortSignal.timeout(180_000) });
      if (!r.ok) throw new Error(`${url}: HTTP ${r.status}`);
      return Buffer.from(await r.arrayBuffer());
    } catch (e) {
      if (attempt >= 3) throw e;
      console.log(`[stage] ${e.message}; retrying`);
    }
  }
}

/**
 * Wraps Node in a minimal "Rift Agent.app". macOS privacy settings identify a bare executable by
 * its path and file name ("node"), but an app by its bundle ID, name and signature. An ad-hoc
 * signature is identified by its hash, so nothing in here may vary between agent releases (no
 * agent version, no timestamps): any difference makes macOS ask for permissions again.
 */
function macAgentApp(node) {
  const contents = join(out, 'node', 'Rift Agent.app', 'Contents');
  mkdirSync(join(contents, 'MacOS'), { recursive: true });
  mkdirSync(join(contents, 'Resources'), { recursive: true });
  cpSync(node, join(contents, 'MacOS', 'rift-agent'));
  cpSync(join(repo, 'desktop', 'build', 'agent.icns'), join(contents, 'Resources', 'agent.icns'));
  writeFileSync(
    join(contents, 'Info.plist'),
    `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>com.rift.agent</string>
  <key>CFBundleName</key><string>Rift Agent</string>
  <key>CFBundleDisplayName</key><string>Rift Agent</string>
  <key>CFBundleExecutable</key><string>rift-agent</string>
  <key>CFBundleIconFile</key><string>agent</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSUIElement</key><true/>
</dict></plist>
`,
  );
  const entitlements = join(repo, 'desktop', 'build', 'entitlements.mac.plist');
  sh('/usr/bin/codesign', ['--force', '--sign', '-', '--options', 'runtime', '--entitlements', entitlements, dirname(contents)]);
}

console.log(`[stage] ${target}`);
rmSync(out, { recursive: true, force: true });
mkdirSync(join(out, 'agent'), { recursive: true });

// 1. Agent build output.
sh('npm', ['run', 'build'], agentSrc);
for (const f of ['package.json', 'package-lock.json']) cpSync(join(agentSrc, f), join(out, 'agent', f));
cpSync(join(agentSrc, 'dist'), join(out, 'agent', 'dist'), { recursive: true });
mkdirSync(join(out, 'agent', 'vendor'), { recursive: true });
cpSync(join(agentSrc, 'vendor', 'idb'), join(out, 'agent', 'vendor', 'idb'), { recursive: true });
cpSync(join(repo, 'THIRD_PARTY.md'), join(out, 'THIRD_PARTY.md'));

// 2. scrcpy-server (Apache-2.0), checksum-pinned like scripts/setup.sh.
const jarName = `scrcpy-server-v${SCRCPY_VERSION}.jar`;
const localJar = join(agentSrc, 'vendor', jarName);
const jar = existsSync(localJar) ? readFileSync(localJar) : await download(`https://github.com/Genymobile/scrcpy/releases/download/v${SCRCPY_VERSION}/scrcpy-server-v${SCRCPY_VERSION}`);
if (sha256(jar) !== SCRCPY_SHA256) throw new Error('scrcpy-server checksum mismatch');
writeFileSync(join(out, 'agent', 'vendor', jarName), jar);

// 3. Production dependencies for the target platform (prebuilt N-API addons come as optional
//    per-platform packages, so optional deps stay on and npm filters them by --os/--cpu).
sh('npm', ['ci', '--omit=dev', `--os=${os}`, `--cpu=${cpu}`, '--ignore-scripts', '--no-audit', '--no-fund'], join(out, 'agent'));
const anth = join(out, 'agent', 'node_modules', '@anthropic-ai');
for (const d of readdirSync(anth)) if (d.startsWith('claude-agent-sdk-')) rmSync(join(anth, d), { recursive: true, force: true });
const ndc = join(out, 'agent', 'node_modules', '@node-datachannel');
const addon = existsSync(ndc) ? readdirSync(ndc) : [];
// Names carry an ABI suffix: win32-x64-msvc, linux-x64-gnu, darwin-arm64.
const mine = (d) => d === `${os}-${cpu}` || d.startsWith(`${os}-${cpu}-`);
if (!addon.some(mine)) throw new Error(`node-datachannel has no prebuilt package for ${os}-${cpu} (found: ${addon.join(', ') || 'none'})`);
// What runs scripts in a Terminal window.
if (os === 'darwin') {
  mkdirSync(join(out, 'agent', 'native'), { recursive: true });
  for (const f of ['window-host.mjs', 'tty-wait.mjs']) cpSync(join(agentSrc, 'native', f), join(out, 'agent', 'native', f));
}

// node-pty (the phone's Terminal) ships prebuilds for macOS and Windows inside its package. Linux
// has none (it would need node-gyp), so the agent just leaves the terminal capability out there.
if (os !== 'linux') {
  const pre = join(out, 'agent', 'node_modules', 'node-pty', 'prebuilds', `${os}-${cpu}`);
  if (!existsSync(join(pre, os === 'win32' ? 'conpty.node' : 'pty.node'))) throw new Error(`node-pty has no prebuild for ${os}-${cpu}`);
  // --ignore-scripts skips node-pty's postinstall, which would make spawn-helper executable.
  if (os === 'darwin') chmodSync(join(pre, 'spawn-helper'), 0o755);
}

// macOS helpers (temperature, computer controls), built for the target arch; Windows gets a script.
if (os === 'darwin') {
  mkdirSync(join(out, 'agent', 'bin'), { recursive: true });
  const arch = cpu === 'arm64' ? 'arm64' : 'x86_64';
  for (const name of ['rift-sensors', 'rift-control'])
    sh('/usr/bin/swiftc', ['-O', '-target', `${arch}-apple-macos13`, join(agentSrc, 'native', `${name}.swift`), '-o', join(out, 'agent', 'bin', name)]);
}
if (os === 'win32') {
  mkdirSync(join(out, 'agent', 'native'), { recursive: true });
  cpSync(join(agentSrc, 'native', 'rift-control.ps1'), join(out, 'agent', 'native', 'rift-control.ps1'));
}

// 4. Node.js runtime, verified against the release's SHASUMS256.txt.
const base = `https://nodejs.org/dist/${NODE_VERSION}`;
const sums = (await download(`${base}/SHASUMS256.txt`)).toString('utf8');
const file = os === 'win32' ? `node-${NODE_VERSION}-win-${cpu}.zip` : `node-${NODE_VERSION}-${os}-${cpu}.tar.gz`;
const want = sums.split('\n').find((l) => l.endsWith(`  ${file}`))?.split(/\s+/)[0];
if (!want) throw new Error(`${file} not in SHASUMS256.txt`);
const archive = await download(`${base}/${file}`);
if (sha256(archive) !== want) throw new Error(`${file} checksum mismatch`);
const tmp = join(tmpdir(), `rift-stage-${process.pid}`);
mkdirSync(tmp, { recursive: true });
writeFileSync(join(tmp, file), archive);
mkdirSync(join(out, 'node'), { recursive: true });
const top = file.replace(/\.(zip|tar\.gz)$/, '');
if (os === 'win32') {
  sh('unzip', ['-q', '-j', join(tmp, file), `${top}/node.exe`, `${top}/LICENSE`, '-d', join(out, 'node')]);
} else {
  sh('tar', ['-xzf', join(tmp, file), '-C', tmp, `${top}/bin/node`, `${top}/LICENSE`]);
  if (os === 'darwin') macAgentApp(join(tmp, top, 'bin', 'node'));
  else {
    mkdirSync(join(out, 'node', 'bin'), { recursive: true });
    cpSync(join(tmp, top, 'bin', 'node'), join(out, 'node', 'bin', 'node'));
  }
  cpSync(join(tmp, top, 'LICENSE'), join(out, 'node', 'LICENSE'));
}
rmSync(tmp, { recursive: true, force: true });

const size = execFileSync('du', ['-sh', out]).toString().split('\t')[0];
console.log(`[stage] runtime/ ready for ${target} (${size})`);
