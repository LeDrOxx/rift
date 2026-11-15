import { query, type Query } from '@anthropic-ai/claude-agent-sdk';
import { subscriptionEnv } from './sessions.js';

/**
 * Plan usage (the data behind Claude Code's /usage). The SDK call is marked experimental, so it is
 * isolated here and normalised into a small stable shape; failures return `available: false`.
 * Reading it never sends a prompt (zero tokens).
 */
export interface UsageWindow {
  key: string; // five_hour | seven_day | model:<name>
  label: string;
  usedPercent: number;
  resetsAt?: number; // epoch ms
  severity?: 'normal' | 'warning' | 'critical' | string;
}

export interface UsageSnapshot {
  available: boolean;
  subscription?: string;
  windows: UsageWindow[];
  extraUsageEnabled?: boolean;
  fetchedAt: number;
  error?: string;
}

type UsageFn = (opts: { skipBehaviors: boolean }) => Promise<any>;
const usageOf = (q: Query): UsageFn => (q as any).usage_EXPERIMENTAL_MAY_CHANGE_DO_NOT_RELY_ON_THIS_API_YET.bind(q);

export function normalizeUsage(raw: any, now = Date.now()): UsageSnapshot {
  const rl = raw?.rate_limits;
  if (!raw?.rate_limits_available || !rl) return { available: false, windows: [], fetchedAt: now, subscription: raw?.subscription_type ?? undefined };
  const ms = (s: unknown) => (typeof s === 'string' && !Number.isNaN(Date.parse(s)) ? Date.parse(s) : undefined);
  const severityFor = (kind: string) => (Array.isArray(rl.limits) ? rl.limits.find((l: any) => l.kind === kind)?.severity : undefined);
  const windows: UsageWindow[] = [];
  if (rl.five_hour?.utilization != null) {
    windows.push({ key: 'five_hour', label: 'Session (5-hour)', usedPercent: rl.five_hour.utilization, resetsAt: ms(rl.five_hour.resets_at), severity: severityFor('session') });
  }
  if (rl.seven_day?.utilization != null) {
    windows.push({ key: 'seven_day', label: 'Weekly (all models)', usedPercent: rl.seven_day.utilization, resetsAt: ms(rl.seven_day.resets_at), severity: severityFor('weekly_all') });
  }
  for (const m of Array.isArray(rl.model_scoped) ? rl.model_scoped : []) {
    if (m?.utilization == null) continue;
    windows.push({ key: `model:${m.display_name}`, label: `Weekly (${m.display_name})`, usedPercent: m.utilization, resetsAt: ms(m.resets_at), severity: severityFor('weekly_scoped') });
  }
  return {
    available: true,
    subscription: raw.subscription_type ?? undefined,
    windows: windows.map((w) => ({ ...w, usedPercent: Math.max(0, Math.min(100, Math.round(w.usedPercent))) })),
    extraUsageEnabled: rl.extra_usage ? !!rl.extra_usage.is_enabled : undefined,
    fetchedAt: now,
  };
}

export class UsageTracker {
  private cache?: UsageSnapshot;
  private inflight?: Promise<UsageSnapshot>;

  /** `liveQuery` returns a running session's Query to ask (avoids spawning a process). */
  constructor(private liveQuery: () => Query | undefined, private onUpdate: (u: UsageSnapshot) => void) {}

  async get(force = false): Promise<UsageSnapshot> {
    if (!force && this.cache && Date.now() - this.cache.fetchedAt < 60_000) return this.cache;
    this.inflight ??= this.fetch().finally(() => (this.inflight = undefined));
    return this.inflight;
  }

  private async fetch(): Promise<UsageSnapshot> {
    let snap: UsageSnapshot;
    try {
      const live = this.liveQuery();
      const raw = live ? await withTimeout(usageOf(live)({ skipBehaviors: true })) : await idleUsage();
      snap = normalizeUsage(raw);
    } catch (e) {
      snap = { available: false, windows: [], fetchedAt: Date.now(), error: (e as Error).message };
      if (this.cache?.available) return this.cache; // keep showing the last good numbers
    }
    this.cache = snap;
    this.onUpdate(snap);
    return snap;
  }
}

async function idleUsage(): Promise<any> {
  // eslint-disable-next-line require-yield
  async function* idle() {
    await new Promise(() => {});
  }
  const q = query({ prompt: idle() as any, options: { cwd: process.cwd(), env: subscriptionEnv() } });
  try {
    return await withTimeout(usageOf(q)({ skipBehaviors: true }));
  } finally {
    q.close();
  }
}

function withTimeout<T>(p: Promise<T>, ms = 45_000): Promise<T> {
  return Promise.race([p, new Promise<T>((_, rej) => setTimeout(() => rej(new Error('usage request timed out')), ms))]);
}
