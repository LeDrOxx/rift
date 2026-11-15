import { mkdirSync, readFileSync, writeFileSync, existsSync } from 'node:fs';
import { homedir } from 'node:os';
import { join, resolve } from 'node:path';
import { randomBytes } from 'node:crypto';

export const RIFT_DIR = process.env.RIFT_HOME ?? join(homedir(), '.rift');
export const PROTOCOL_VERSION = 1;

export type PermissionModeSetting = 'default' | 'acceptEdits' | 'auto' | 'plan';
export const PERMISSION_MODES: readonly PermissionModeSetting[] = ['default', 'acceptEdits', 'auto', 'plan'];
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
  /** Model for new sessions (last one picked in the app or VS Code). Unset = Claude Code's default. */
  model?: string;
  /** Effort level for new sessions. Unset = the model's default. */
  effort?: EffortSetting;
  autoHotReload: boolean;
  /** Optional: require the Tailscale-User-Login header from `tailscale serve` to match. */
  tailscaleLogin?: string;
  /** Hostname printed in the pairing QR (MagicDNS name). Filled by setup.sh. */
  publicHost?: string;
}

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
    permissionMode: 'default',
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
