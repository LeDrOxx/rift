import { existsSync } from 'node:fs';
import { createRequire } from 'node:module';
import { homedir } from 'node:os';
import { delimiter, join } from 'node:path';
import { IS_WIN, toolEnv } from './proc.js';

const require = createRequire(import.meta.url);
const EXE = IS_WIN ? 'claude.exe' : 'claude';

/** True when the SDK's own platform package (the full Claude Code binary, ~350 MB) is installed. */
function sdkBinaryBundled(): boolean {
  try {
    require.resolve(`@anthropic-ai/claude-agent-sdk-${process.platform}-${process.arch}/package.json`);
    return true;
  } catch {
    return false;
  }
}

/**
 * The user's own Claude Code install: the native installer's `~/.local/bin`, then PATH. Only real
 * executables count: an npm `.cmd` shim can't be started without a shell on Windows, so for an npm
 * install we use the package it points to (its native binary, or `cli.js`, which the SDK runs
 * with node).
 */
export function userClaude(): string | undefined {
  const env = toolEnv();
  const pathVar = Object.entries(env).find(([k]) => k.toUpperCase() === 'PATH')?.[1] ?? '';
  const dirs = [join(homedir(), '.local', 'bin'), ...pathVar.split(delimiter)].filter(Boolean);
  const exe = dirs.map((d) => join(d, EXE)).find((p) => existsSync(p));
  if (exe || !IS_WIN) return exe;
  const npmDirs = [...dirs.filter((d) => existsSync(join(d, 'claude.cmd'))), process.env.APPDATA && join(process.env.APPDATA, 'npm')];
  for (const d of npmDirs) {
    if (!d) continue;
    const pkg = join(d, 'node_modules', '@anthropic-ai', 'claude-code');
    const hit = [join(pkg, 'bin', 'claude.exe'), join(pkg, 'cli.js')].find((p) => existsSync(p));
    if (hit) return hit;
  }
  return undefined;
}

let cached: { path?: string } | undefined;

/**
 * Which Claude Code binary sessions run. Dev checkouts use the SDK's bundled one. The packaged
 * agent (inside the VS Code extension) leaves that package out and runs the user's own install,
 * which is also where they signed in. `RIFT_CLAUDE` overrides both.
 */
export function claudeExecutable(): string | undefined {
  if (process.env.RIFT_CLAUDE) return process.env.RIFT_CLAUDE;
  if (!cached) cached = { path: sdkBinaryBundled() ? undefined : userClaude() };
  return cached.path;
}

/** Spread into SDK `query()` options. */
export function claudeExecOption(): { pathToClaudeCodeExecutable?: string } {
  const p = claudeExecutable();
  return p ? { pathToClaudeCodeExecutable: p } : {};
}
