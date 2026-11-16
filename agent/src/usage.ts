import { query, type Query } from '@anthropic-ai/claude-agent-sdk';
import { subscriptionEnv } from './sessions.js';
import { claudeExecOption } from './claudeBin.js';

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
  /** Some numbers are carried over from an earlier read because the latest one looked degraded. */
  stale?: boolean;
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

const SAME_WINDOW_MS = 10 * 60_000;

/**
 * Guards against degraded reads (seen right after a network change): within a window usage only
 * goes up, and a window doesn't vanish before its reset. A read that breaks either rule keeps the
 * previous numbers for that window and is flagged `stale`.
 */
export function reconcileUsage(prev: UsageSnapshot | undefined, next: UsageSnapshot, now = Date.now()): UsageSnapshot {
  if (!prev?.available) return next;
  if (!next.available) return { ...prev, stale: true, error: next.error };
  let stale = false;
  const windows = next.windows.map((w) => {
    const old = prev.windows.find((p) => p.key === w.key);
    if (!old || old.resetsAt == null || old.resetsAt <= now) return w;
    const sameWindow = w.resetsAt == null || Math.abs(w.resetsAt - old.resetsAt) < SAME_WINDOW_MS;
    if (sameWindow && w.usedPercent < old.usedPercent) {
      stale = true;
      return { ...w, usedPercent: old.usedPercent, resetsAt: old.resetsAt };
    }
    return w;
  });
  for (const old of prev.windows) {
    if (old.resetsAt != null && old.resetsAt > now && !windows.some((w) => w.key === old.key)) {
      stale = true;
      windows.push(old);
    }
  }
  return { ...next, windows, stale: stale || undefined };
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
      snap = await this.read();
    } catch (e) {
      snap = { available: false, windows: [], fetchedAt: Date.now(), error: (e as Error).message };
      if (this.cache?.available) return this.cache; // keep showing the last good numbers (fetchedAt stays old)
    }
    this.cache = snap;
    this.onUpdate(snap);
    return snap;
  }

  /**
   * Asks a running session's Claude Code first (no extra process). That process outlives network
   * changes and can hang on dead connections or answer from stale state, so a slow or degraded
   * answer is retried once in a fresh process before falling back to the last good numbers.
   */
  private async read(): Promise<UsageSnapshot> {
    const live = this.liveQuery();
    if (live) {
      try {
        const snap = reconcileUsage(this.cache, normalizeUsage(await withTimeout(usageOf(live)({ skipBehaviors: true }), 15_000)));
        if (!snap.stale) return snap;
      } catch {
        /* retry in a fresh process */
      }
    }
    return reconcileUsage(this.cache, normalizeUsage(await idleUsage()));
  }
}

async function idleUsage(): Promise<any> {
  // eslint-disable-next-line require-yield
  async function* idle() {
    await new Promise(() => {});
  }
  const q = query({ prompt: idle() as any, options: { ...claudeExecOption(), cwd: process.cwd(), env: subscriptionEnv() } });
  try {
    return await withTimeout(usageOf(q)({ skipBehaviors: true }));
  } finally {
    q.close();
  }
}

function withTimeout<T>(p: Promise<T>, ms = 45_000): Promise<T> {
  return Promise.race([p, new Promise<T>((_, rej) => setTimeout(() => rej(new Error('usage request timed out')), ms))]);
}
