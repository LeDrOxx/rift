import { mkdirSync, readFileSync, statSync, writeFileSync, existsSync } from 'node:fs';
import { homedir, userInfo } from 'node:os';
import { isAbsolute, join, parse, resolve, sep } from 'node:path';
import { randomBytes } from 'node:crypto';

export const RIFT_DIR = process.env.RIFT_HOME ?? join(homedir(), '.rift');
export const PROTOCOL_VERSION = 1;
/** The agent's version, from its package.json (one level up from both src/ and dist/). */
export const AGENT_VERSION: string = JSON.parse(readFileSync(new URL('../package.json', import.meta.url), 'utf8')).version;

/**
 * Local admin channel (pair codes, devices, status) for the CLI and the VS Code extension. A Unix
 * socket with owner-only permissions on macOS/Linux; on Windows a named pipe, whose default ACL
 * also limits it to the current user (and administrators).
 */
export function adminEndpoint(platform: NodeJS.Platform = process.platform, dir = RIFT_DIR): string {
  if (platform === 'win32') {
    const user = (() => {
      try {
        return userInfo().username;
      } catch {
        return process.env.USERNAME ?? 'user';
      }
    })();
    return `\\\\.\\pipe\\rift-admin-${user.replace(/[^A-Za-z0-9_.-]/g, '_')}`;
  }
  return join(dir, 'admin.sock');
}

export type PermissionModeSetting = 'default' | 'acceptEdits' | 'auto' | 'plan';
export const PERMISSION_MODES: readonly PermissionModeSetting[] = ['default', 'acceptEdits', 'auto', 'plan'];
/** What the preview tab shows: simulators/emulators, a Chrome page, or both (chosen at onboarding). */
export type PreviewMode = 'mobile' | 'web' | 'both';
export const PREVIEW_MODES: readonly PreviewMode[] = ['mobile', 'web', 'both'];
export type EffortSetting = 'low' | 'medium' | 'high' | 'xhigh' | 'max';
export const EFFORT_LEVELS: readonly EffortSetting[] = ['low', 'medium', 'high', 'xhigh', 'max'];
/** Agentic turns per prompt. 40 was the default before 0.x and cut long tasks short. */
export const DEFAULT_MAX_TURNS = 200;
const OLD_DEFAULT_MAX_TURNS = 40;
export const MAX_TURNS_LIMIT = 1000;

/**
 * A stored turn limit clamped to 1–MAX_TURNS_LIMIT. The old default (40) was written back to every
 * config, so it is migrated unless the user picked it themselves (`chosen`).
 */
export function normalizeMaxTurns(v: unknown, chosen = false): number {
  if (!Number.isInteger(v)) return DEFAULT_MAX_TURNS;
  const n = v as number;
  if (n === OLD_DEFAULT_MAX_TURNS && !chosen) return DEFAULT_MAX_TURNS;
  return Math.min(MAX_TURNS_LIMIT, Math.max(1, n));
}

export interface RiftConfig {
  /** Port the agent listens on, bound to 127.0.0.1 only. */
  port: number;
  /** Folders the phone may open projects in. Never $HOME itself. */
  allowedRoots: string[];
  /** ntfy topic used for generic push notifications (random, private). */
  ntfyTopic: string;
  ntfyServer: string;
  notifications: boolean;
  permissionMode: PermissionModeSetting;
  /** Model for new sessions (last one picked in the app or VS Code). Aliases are pinned via PINNED_MODELS. */
  model?: string;
  /** Effort level for new sessions. Unset = the model's default. */
  effort?: EffortSetting;
  /** Max agentic turns (model round-trips) per prompt before Claude stops. */
  maxTurns: number;
  /** Set once the user picks a turn limit, so the old-default migration leaves it alone. */
  maxTurnsChosen?: boolean;
  /** Built-in tools Claude may use; anything else is removed from its context. */
  tools: string[];
  /** Load MCP servers from user/project settings and plugins too. Off = only Rift's own server. */
  extraMcp: boolean;
  /**
   * Give sessions the account's claude.ai connectors (ClickUp, Gmail, …). Their tools stay
   * deferred behind ToolSearch, so only their names cost tokens until Claude loads one.
   */
  connectors: boolean;
  /** Let Claude start subagents (adds the Agent tool to new sessions). On by default; turning it off saves quota. */
  subagents: boolean;
  /** Optional estimated-USD ceiling per session (cumulative); Claude stops when it is reached. */
  maxBudgetUsd?: number;
  autoHotReload: boolean;
  /** Unset until the user picks it on the phone's onboarding screen. */
  previewMode?: PreviewMode;
  /** Let the web preview open any http(s) URL, not just the Mac's localhost dev servers. */
  browserAnyUrl?: boolean;
  /** Optional: require the Tailscale-User-Login header from `tailscale serve` to match. */
  tailscaleLogin?: string;
  /** Hostname printed in the pairing QR (MagicDNS name). Filled by setup.sh. */
  publicHost?: string;
  /**
   * Set once the user turned on secure access through setup: the agent then turns `tailscale serve`
   * back on at startup if it has disappeared (never replacing a Serve setup for something else).
   */
  manageServe?: boolean;
}

/**
 * Fallback for version-less aliases until Claude Code has reported what they resolve to
 * (`learnModelAliases`). Rift never sends an alias: it always pins to an exact ID.
 */
export const PINNED_MODELS: Readonly<Record<string, string>> = {
  default: 'claude-opus-5-5',
  opus: 'claude-opus-5-5',
  sonnet: 'claude-sonnet-5-5',
  haiku: 'claude-haiku-5-5',
  fable: 'claude-fable-5-2',
};
export const DEFAULT_MODEL = PINNED_MODELS.default;

const EXACT_ID = /^claude-[a-z0-9.\-]+$/;
/** Alias → exact ID as reported by the running Claude Code (`ModelInfo.resolvedModel`). */
const learned = new Map<string, string>();

/** Records what each alias resolves to, so new model generations are picked up without a release. */
export function learnModelAliases(models: { value: string; resolvedModel?: string }[]): void {
  for (const m of models) {
    const alias = /^([a-z]+)(\[[^\]]+\])?$/.exec(m.value)?.[1];
    const id = m.resolvedModel?.replace(/\[[^\]]+\]$/, '');
    if (alias && id && EXACT_ID.test(id)) learned.set(alias, id);
  }
}

/** Maps an alias (optionally with a suffix such as `[1m]`) to its pinned ID; exact IDs pass through. */
export function pinModel(model: string | undefined): string {
  if (!model) return learned.get('default') ?? DEFAULT_MODEL;
  const m = /^([a-z]+)(\[[^\]]+\])?$/.exec(model);
  const pinned = m && (learned.get(m[1]) ?? PINNED_MODELS[m[1]]);
  return pinned ? pinned + (m[2] ?? '') : model;
}

/**
 * Built-ins only: no subagents (Agent), cron or worktrees. No Skill tool either: listing ~80 plugin
 * skills adds ~11k tokens to every request. Skills you pick from the / menu still load without it.
 */
export const DEFAULT_TOOLS = [
  'Read', 'Edit', 'Write', 'NotebookEdit', 'Bash', 'Grep', 'Glob',
  'TodoWrite', 'WebFetch', 'WebSearch', 'AskUserQuestion', 'ExitPlanMode',
];

export function expandHome(p: string): string {
  return p.startsWith('~') ? join(homedir(), p.slice(1)) : p;
}

export function defaults(): RiftConfig {
  return {
    port: 7878,
    allowedRoots:
      process.platform === 'win32'
        ? ['~/Workspace', '~/StudioProjects', '~/source/repos', '~/Documents/GitHub', '~/Projects']
        : ['~/Workspace', '~/StudioProjects'],
    ntfyTopic: `rift-${randomBytes(12).toString('hex')}`,
    ntfyServer: 'https://ntfy.sh',
    notifications: true,
    permissionMode: 'auto',
    model: DEFAULT_MODEL,
    maxTurns: DEFAULT_MAX_TURNS,
    tools: DEFAULT_TOOLS,
    extraMcp: false,
    connectors: true,
    subagents: true,
    autoHotReload: true,
  };
}

const CONFIG_PATH = join(RIFT_DIR, 'config.json');

export function loadConfig(): RiftConfig {
  mkdirSync(RIFT_DIR, { recursive: true, mode: 0o700 });
  let cfg = defaults();
  if (existsSync(CONFIG_PATH)) {
    cfg = { ...cfg, ...JSON.parse(readFileSync(CONFIG_PATH, 'utf8')) };
  }
  cfg.model = pinModel(cfg.model);
  cfg.maxTurns = normalizeMaxTurns(cfg.maxTurns, cfg.maxTurnsChosen);
  // Refuse $HOME (or above) as an allowed root: it holds keys and other sensitive folders.
  cfg.allowedRoots = cfg.allowedRoots.filter(isSafeRoot);
  saveConfig(cfg);
  return cfg;
}

/** A root may not be a drive/filesystem root, $HOME itself, or any folder above $HOME. */
export function isSafeRoot(r: string): boolean {
  const home = resolve(homedir()).toLowerCase();
  const abs = resolve(expandHome(r));
  const low = abs.toLowerCase();
  return abs !== parse(abs).root && low !== home && !home.startsWith(low + sep);
}

/** Adds an existing folder as an allowed root. Returns false if it is unsafe, missing or already covered. */
export function addAllowedRoot(cfg: RiftConfig, path: string): boolean {
  if (!path || !isAbsolute(path) || !isSafeRoot(path)) return false;
  try {
    if (!statSync(path).isDirectory()) return false;
  } catch {
    return false;
  }
  const abs = resolve(path).toLowerCase();
  const covered = cfg.allowedRoots.some((r) => {
    const root = resolve(expandHome(r)).toLowerCase();
    return abs === root || abs.startsWith(root + sep);
  });
  if (covered) return false;
  cfg.allowedRoots.push(resolve(path));
  return true;
}

export function saveConfig(cfg: RiftConfig): void {
  mkdirSync(RIFT_DIR, { recursive: true, mode: 0o700 });
  writeFileSync(CONFIG_PATH, JSON.stringify(cfg, null, 2) + '\n', { mode: 0o600 });
}
