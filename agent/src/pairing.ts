import type { RiftConfig } from './config.js';
import { tailscaleInfo } from './system.js';

/**
 * The `rift://pair?...` link a phone scans. The host is this computer's MagicDNS name; the IP lets
 * the app connect even where Dart can't resolve MagicDNS names (iOS).
 */
export async function pairLink(cfg: RiftConfig, code: string): Promise<{ url: string; host: string }> {
  const ts = await tailscaleInfo();
  const host = cfg.publicHost ?? ts.dnsName;
  if (!host) throw new Error("Could not find this computer's Tailscale name. Is Tailscale running and signed in?");
  return { url: `rift://pair?host=${encodeURIComponent(host)}&code=${code}${ts.ip ? `&ip=${ts.ip}` : ''}`, host };
}
