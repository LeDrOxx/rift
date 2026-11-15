import type { DatabaseSync } from 'node:sqlite';
import { kvGet, kvSet } from './db.js';
import type { EventBus } from './events.js';
import type { Notifier } from './notify.js';
import { RpcError } from './rpcError.js';

export type QuotaStatus = 'ok' | 'warning' | 'exhausted';

export interface QuotaState {
  status: QuotaStatus;
  /** Epoch ms when the limiting window resets, if known. */
  resetsAt?: number;
  limitType?: string;
  /** 0–100 when known. */
  utilization?: number;
  reason?: string;
  updatedAt: number;
}

/** Subset of the SDK's SDKRateLimitInfo we rely on. */
export interface RateLimitInfo {
  status: 'allowed' | 'allowed_warning' | 'rejected';
  resetsAt?: number;
  rateLimitType?: string;
  utilization?: number;
  isUsingOverage?: boolean;
  overageInUse?: boolean;
}

/** Text fallbacks for CLI builds whose limit errors arrive as plain text. */
const LIMIT_PATTERNS = [
  /usage limit reached/i,
  /hit your (?:usage )?limit/i,
  /(?:5|five)-hour limit reached/i,
  /weekly limit reached/i,
  /rate[_ ]limit(?:_error| exceeded)/i,
];

export function toMs(t: number | undefined): number | undefined {
  if (t === undefined || !Number.isFinite(t) || t <= 0) return undefined;
  return t < 1e12 ? t * 1000 : t; // the SDK reports epoch seconds
}

/** Best-effort extraction of "resets 3pm" / "resets at 15:00" / "|1712345678" from limit text. */
export function parseResetFromText(text: string, now = new Date()): number | undefined {
  const epoch = /\|(\d{10,13})\b/.exec(text);
  if (epoch) return toMs(Number(epoch[1]));
  const m = /resets?(?: at)?\s+(\d{1,2})(?::(\d{2}))?\s*(am|pm)?/i.exec(text);
  if (!m) return undefined;
  let h = Number(m[1]);
  const min = Number(m[2] ?? 0);
  const ap = m[3]?.toLowerCase();
  if (ap === 'pm' && h < 12) h += 12;
  if (ap === 'am' && h === 12) h = 0;
  const d = new Date(now);
  d.setHours(h, min, 0, 0);
  if (d.getTime() <= now.getTime()) d.setDate(d.getDate() + 1);
  return d.getTime();
}

export function looksLikeLimit(text: string): boolean {
  return LIMIT_PATTERNS.some((p) => p.test(text));
}

/**
 * Stops prompting when the plan quota runs out and tells the phone. It never resumes sending on
 * its own; queued prompts are only released at reset if the user opted in.
 */
export class QuotaGuard {
  private state: QuotaState;
  private resetTimer?: NodeJS.Timeout;
  private warnedWindow?: string;
  private onReset: Array<() => void> = [];

  constructor(private db: DatabaseSync, private bus: EventBus, private notifier: Notifier) {
    const saved = kvGet<QuotaState>(db, 'quota');
    // States saved before the percent fix hold a 0–1 fraction.
    this.state = saved ? { ...saved, utilization: toPercent(saved.utilization) } : { status: 'ok', updatedAt: Date.now() };
    this.armTimer();
  }

  get(): QuotaState {
    this.expireIfDue();
    return this.state;
  }

  onAvailable(fn: () => void): void {
    this.onReset.push(fn);
  }

  /** Throws QUOTA_EXHAUSTED while the quota is used up. */
  assertCanSend(): void {
    this.expireIfDue();
    if (this.state.status === 'exhausted') {
      throw new RpcError('QUOTA_EXHAUSTED', 'Claude quota reached', { resetsAt: this.state.resetsAt });
    }
  }

  /** Handles the SDK's `rate_limit_event`. Returns true when the turn must stop. */
  onRateLimit(raw: RateLimitInfo): boolean {
    // The SDK reports utilization as a 0–1 fraction; everything downstream shows percent.
    const info = { ...raw, utilization: toPercent(raw.utilization) };
    const resetsAt = toMs(info.resetsAt);
    if (info.status === 'rejected') {
      this.exhaust({ resetsAt, limitType: info.rateLimitType, utilization: info.utilization, reason: 'limit' });
      return true;
    }
    if (info.isUsingOverage || info.overageInUse) {
      // The plan is used up and the account started spending extra usage: stop, as requested.
      this.exhaust({ resetsAt, limitType: info.rateLimitType, utilization: info.utilization, reason: 'extra_usage' });
      return true;
    }
    if (info.status === 'allowed_warning') {
      this.set({ status: 'warning', resetsAt, limitType: info.rateLimitType, utilization: info.utilization });
      const key = `${info.rateLimitType}:${resetsAt}`;
      if (this.warnedWindow !== key) {
        this.warnedWindow = key;
        void this.notifier.send({
          title: 'Claude quota running low',
          body: info.utilization ? `${Math.round(info.utilization)}% of your plan limit used` : 'Approaching your plan limit',
          tags: ['warning'],
        });
      }
      return false;
    }
    if (this.state.status !== 'ok') this.set({ status: 'ok', utilization: info.utilization, limitType: info.rateLimitType });
    return false;
  }

  /** Assistant message carrying `error: 'rate_limit'`, or a limit-looking error text. */
  onLimitText(text: string): boolean {
    if (!looksLikeLimit(text)) return false;
    this.exhaust({ resetsAt: parseResetFromText(text), reason: 'limit' });
    return true;
  }

  onAssistantError(error: string, text: string): boolean {
    if (error === 'rate_limit') {
      this.exhaust({ resetsAt: parseResetFromText(text), reason: 'limit' });
      return true;
    }
    return false;
  }

  private exhaust(p: Partial<QuotaState>): void {
    const already = this.state.status === 'exhausted';
    this.set({ ...p, status: 'exhausted' });
    if (already) return;
    const when = this.state.resetsAt ? ` · resets ${fmtTime(this.state.resetsAt)}` : '';
    void this.notifier.send({
      title: p.reason === 'extra_usage' ? 'Stopped: plan quota used up' : 'Claude quota reached',
      body: (p.reason === 'extra_usage' ? 'Rift stopped before using extra paid usage' : 'Prompting is paused') + when,
      tags: ['no_entry'],
      priority: 4,
    });
  }

  private set(p: Partial<QuotaState> & { status: QuotaStatus }): void {
    this.state = { ...p, updatedAt: Date.now() };
    kvSet(this.db, 'quota', this.state);
    this.bus.publish('quota.state', this.state);
    this.armTimer();
  }

  private armTimer(): void {
    clearTimeout(this.resetTimer);
    if (this.state.status === 'ok' || !this.state.resetsAt) return;
    const ms = Math.max(0, this.state.resetsAt - Date.now()) + 5_000;
    // setTimeout caps at ~24.8 days; re-arm in chunks.
    this.resetTimer = setTimeout(() => this.expireIfDue(), Math.min(ms, 2 ** 31 - 1));
    this.resetTimer.unref();
  }

  private expireIfDue(): void {
    if (this.state.status === 'ok' || !this.state.resetsAt || Date.now() < this.state.resetsAt) return;
    // A warning's window has rolled over too; clear it quietly.
    if (this.state.status === 'warning') return this.set({ status: 'ok' });
    this.set({ status: 'ok' });
    void this.notifier.send({ title: 'Claude quota available again', body: 'You can prompt from Rift again', tags: ['white_check_mark'] });
    for (const fn of this.onReset) fn();
  }

  /** Test hook / manual override from the CLI. */
  clear(): void {
    this.set({ status: 'ok' });
  }
}

function fmtTime(ms: number): string {
  const d = new Date(ms);
  const sameDay = new Date().toDateString() === d.toDateString();
  const t = d.toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' });
  return sameDay ? t : `${d.toLocaleDateString([], { weekday: 'short' })} ${t}`;
}

/** 0–1 fraction → percent; values already above 1 are taken as percent. */
export function toPercent(u: number | undefined): number | undefined {
  if (u == null || !Number.isFinite(u)) return undefined;
  return u <= 1 ? u * 100 : u;
}
