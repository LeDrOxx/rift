import { mkdirSync, readFileSync, writeFileSync, existsSync } from 'node:fs';
import { homedir } from 'node:os';
import { join, resolve } from 'node:path';
import { randomBytes } from 'node:crypto';

export const RIFT_DIR = process.env.RIFT_HOME ?? join(homedir(), '.rift');
export const PROTOCOL_VERSION = 1;

export type PermissionModeSetting = 'default' | 'acceptEdits' | 'auto' | 'plan';
export const PERMISSION_MODES: readonly PermissionModeSetting[] = ['default', 'acceptEdits', 'auto', 'plan'];
/** What the preview tab shows: simulators/emulators, a Chrome page, or both (chosen at onboarding). */
export type PreviewMode = 'mobile' | 'web' | 'both';
export const PREVIEW_MODES: readonly PreviewMode[] = ['mobile', 'web', 'both'];
export type EffortSetting = 'low' | 'medium' | 'high' | 'xhigh' | 'max';
export const EFFORT_LEVELS: readonly EffortSetting[] = ['low', 'medium', 'high', 'xhigh', 'max'];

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
  /** Built-in tools Claude may use; anything else is removed from its context. */
  tools: string[];
  /** Load MCP servers from user/project settings and plugins too. Off = only Rift's own server. */
  extraMcp: boolean;
  /**
   * Give sessions the account's claude.ai connectors (ClickUp, Gmail, …). Their tools stay
   * deferred behind ToolSearch, so only their names cost tokens until Claude loads one.
   */
  connectors: boolean;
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
}

/**
 * Version-less aliases resolve to whatever Claude Code currently ships, so Rift pins them to exact
 * IDs. Update this table deliberately when moving to a new model generation.
 */
export const PINNED_MODELS: Readonly<Record<string, string>> = {
  default: 'claude-opus-5-5',
  opus: 'claude-opus-5-5',
  sonnet: 'claude-sonnet-5-5',
  haiku: 'claude-haiku-5-5',
  fable: 'claude-fable-5-2',
};
export const DEFAULT_MODEL = PINNED_MODELS.default;

/** Maps an alias (optionally with a suffix such as `[1m]`) to its pinned ID; exact IDs pass through. */
export function pinModel(model: string | undefined): string {
  if (!model) return DEFAULT_MODEL;
  const m = /^([a-z]+)(\[[^\]]+\])?$/.exec(model);
  const pinned = m && PINNED_MODELS[m[1]];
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

function defaults(): RiftConfig {
  return {
    port: 7878,
    allowedRoots: ['~/Workspace', '~/StudioProjects'],
    ntfyTopic: `rift-${randomBytes(12).toString('hex')}`,
    ntfyServer: 'https://ntfy.sh',
    notifications: true,
    permissionMode: 'auto',
    model: DEFAULT_MODEL,
    maxTurns: 40,
    tools: DEFAULT_TOOLS,
    extraMcp: false,
    connectors: true,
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
  if (!Number.isInteger(cfg.maxTurns) || cfg.maxTurns < 1) cfg.maxTurns = 40;
  // Refuse $HOME (or above) as an allowed root: it holds keys and other sensitive folders.
  const home = resolve(homedir());
  cfg.allowedRoots = cfg.allowedRoots.filter((r) => {
    const abs = resolve(expandHome(r));
    return abs !== '/' && abs !== home && !home.startsWith(abs + '/');
  });
  saveConfig(cfg);
  return cfg;
}

export function saveConfig(cfg: RiftConfig): void {
  mkdirSync(RIFT_DIR, { recursive: true, mode: 0o700 });
  writeFileSync(CONFIG_PATH, JSON.stringify(cfg, null, 2) + '\n', { mode: 0o600 });
}
