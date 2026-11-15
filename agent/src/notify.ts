import type { RiftConfig } from './config.js';

export interface Notification {
  /** Generic text only — never code, commands or file paths (it passes through the ntfy server). */
  title: string;
  body: string;
  /** Deep link opened when the notification is tapped, e.g. rift://w/<project>/chat. */
  click?: string;
  tags?: string[];
  priority?: 1 | 2 | 3 | 4 | 5;
}

export interface Notifier {
  send(n: Notification): Promise<void>;
}

/**
 * Posts to ntfy (the ntfy iOS app subscribes to the private random topic). Free Apple signing
 * cannot receive APNs pushes directly, so this is the zero-account option.
 */
export class NtfyNotifier implements Notifier {
  /** Set by the server: true while a phone is connected in the foreground (no need to push). */
  public phoneActive = () => false;

  constructor(private cfg: RiftConfig) {}

  async send(n: Notification): Promise<void> {
    if (!this.cfg.notifications || this.phoneActive()) return;
    const headers: Record<string, string> = {
      Title: ascii(n.title),
      Priority: String(n.priority ?? 3),
    };
    if (n.tags?.length) headers.Tags = n.tags.join(',');
    if (n.click) headers.Click = n.click;
    try {
      await fetch(`${this.cfg.ntfyServer.replace(/\/$/, '')}/${this.cfg.ntfyTopic}`, {
        method: 'POST',
        headers,
        body: n.body,
        signal: AbortSignal.timeout(10_000),
      });
    } catch (e) {
      console.error('[notify] failed:', (e as Error).message);
    }
  }
}

/** HTTP headers must be ASCII; ntfy accepts UTF-8 bodies but titles go in a header. */
function ascii(s: string): string {
  return s.replace(/[^\x20-\x7e]/g, '').slice(0, 120);
}

export class NullNotifier implements Notifier {
  public sent: Notification[] = [];
  async send(n: Notification): Promise<void> {
    this.sent.push(n);
  }
}
