import { existsSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
import { safeRel } from './git.js';

/** A Dart/Flutter launch configuration from the project's `.vscode/launch.json`. */
export interface LaunchConfig {
  name: string;
  /** Working directory relative to the project ('' = project root). */
  cwd: string;
  program?: string;
  mode: 'debug' | 'profile' | 'release';
  /** Extra `flutter run` arguments (`args` + `toolArgs`). */
  args: string[];
  env: Record<string, string>;
}

/** Strips // and /* *\/ comments and trailing commas, leaving string contents alone. */
export function stripJsonc(src: string): string {
  let out = '';
  let i = 0;
  while (i < src.length) {
    const c = src[i];
    if (c === '"') {
      const start = i++;
      while (i < src.length && src[i] !== '"') i += src[i] === '\\' ? 2 : 1;
      out += src.slice(start, ++i);
    } else if (c === '/' && src[i + 1] === '/') {
      while (i < src.length && src[i] !== '\n') i++;
    } else if (c === '/' && src[i + 1] === '*') {
      i = src.indexOf('*/', i + 2);
      i = i < 0 ? src.length : i + 2;
    } else {
      out += c;
      i++;
    }
  }
  return out.replace(/,(\s*[}\]])/g, '$1');
}

const strings = (v: unknown): string[] => (Array.isArray(v) ? v.filter((x): x is string => typeof x === 'string') : []);

/**
 * The project's Dart launch configurations, as VS Code would show them. Paths are kept inside the
 * project; `${workspaceFolder}` is expanded. Returns [] when there's no (valid) launch.json.
 */
export function readLaunchConfigs(project: string): LaunchConfig[] {
  const file = join(project, '.vscode', 'launch.json');
  if (!existsSync(file)) return [];
  let json: any;
  try {
    json = JSON.parse(stripJsonc(readFileSync(file, 'utf8')));
  } catch {
    return [];
  }
  const sub = (s: string) => s.replace(/\$\{workspaceFolder(?::[^}]*)?\}/g, project).replace(/\$\{workspaceRoot\}/g, project);
  const out: LaunchConfig[] = [];
  for (const c of Array.isArray(json?.configurations) ? json.configurations : []) {
    if (c?.type !== 'dart' || (c.request ?? 'launch') !== 'launch' || typeof c.name !== 'string') continue;
    try {
      const cwd = typeof c.cwd === 'string' && c.cwd ? safeRel(project, sub(c.cwd)) : '';
      const base = join(project, cwd);
      const program = typeof c.program === 'string' && c.program ? safeRel(base, sub(c.program)) : undefined;
      const mode = c.flutterMode === 'profile' || c.flutterMode === 'release' ? c.flutterMode : 'debug';
      const env: Record<string, string> = {};
      for (const [k, v] of Object.entries(c.env ?? {})) if (typeof v === 'string' || typeof v === 'number') env[k] = sub(String(v));
      out.push({ name: c.name, cwd, program, mode, args: [...strings(c.toolArgs), ...strings(c.args)].map(sub), env });
    } catch {
      /* skip configs whose paths leave the project */
    }
  }
  return out;
}

/** A Node launch configuration (`type: node`) turned into a command Rift can run as a service. */
export interface NodeLaunchConfig {
  name: string;
  cwd: string;
  command: string[];
  env: Record<string, string>;
}

/**
 * Node configurations from `.vscode/launch.json`: `runtimeExecutable` + `runtimeArgs` (e.g.
 * `npm run dev`), or `program` run with node. Paths stay inside the project.
 */
export function readNodeLaunchConfigs(project: string): NodeLaunchConfig[] {
  const file = join(project, '.vscode', 'launch.json');
  if (!existsSync(file)) return [];
  let json: any;
  try {
    json = JSON.parse(stripJsonc(readFileSync(file, 'utf8')));
  } catch {
    return [];
  }
  const sub = (s: string) => s.replace(/\$\{workspaceFolder(?::[^}]*)?\}/g, project).replace(/\$\{workspaceRoot\}/g, project);
  const out: NodeLaunchConfig[] = [];
  for (const c of Array.isArray(json?.configurations) ? json.configurations : []) {
    if ((c?.type !== 'node' && c?.type !== 'pwa-node') || (c.request ?? 'launch') !== 'launch' || typeof c.name !== 'string') continue;
    try {
      const cwd = typeof c.cwd === 'string' && c.cwd && sub(c.cwd) !== project ? safeRel(project, sub(c.cwd)) : '';
      const base = join(project, cwd);
      const runtime = typeof c.runtimeExecutable === 'string' && c.runtimeExecutable ? sub(c.runtimeExecutable) : 'node';
      if (runtime.includes(' ')) continue; // a command line, not a program: Rift never runs shell strings
      const command = [runtime, ...strings(c.runtimeArgs).map(sub)];
      if (typeof c.program === 'string' && c.program) command.push(safeRel(base, sub(c.program)));
      command.push(...strings(c.args).map(sub));
      if (command.length === 1) continue; // bare `node` would just open a REPL
      const env: Record<string, string> = {};
      for (const [k, v] of Object.entries(c.env ?? {})) if (typeof v === 'string' || typeof v === 'number') env[k] = sub(String(v));
      out.push({ name: c.name, cwd, command, env });
    } catch {
      /* skip configs whose paths leave the project */
    }
  }
  return out;
}

/** `flutter run` flags for a configuration (device and --machine are added by the runner). */
export function launchArgs(c: LaunchConfig): string[] {
  const a: string[] = [];
  if (c.program) a.push('-t', c.program);
  if (c.mode !== 'debug') a.push(`--${c.mode}`);
  return [...a, ...c.args];
}
