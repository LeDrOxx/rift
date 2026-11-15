import { randomUUID } from 'node:crypto';
import { basename } from 'node:path';
import type { DatabaseSync } from 'node:sqlite';
import {
  query,
  listSessions,
  getSessionMessages,
  type CanUseTool,
  type McpSdkServerConfigWithInstance,
  type PermissionResult,
  type PermissionUpdate,
  type Query,
  type SDKMessage,
  type SDKUserMessage,
} from '@anthropic-ai/claude-agent-sdk';
import type { RiftConfig } from './config.js';
import type { EventBus } from './events.js';
import * as git from './git.js';
import type { Notifier } from './notify.js';
import type { QuotaGuard } from './quota.js';
import { RpcError } from './rpcError.js';
import { toolEnv } from './proc.js';

const PERMISSION_REMINDER_MS = 10 * 60_000;
const IDLE_CLOSE_MS = 30 * 60_000;
const MAX_TOOL_OUTPUT = 20_000;

/** Env for the Claude process: the Mac's logged-in subscription only, never API keys or 3P providers. */
export function subscriptionEnv(base: NodeJS.ProcessEnv = toolEnv()): Record<string, string> {
  const env: Record<string, string> = {};
  for (const [k, v] of Object.entries(base)) if (v !== undefined) env[k] = v;
  for (const k of ['ANTHROPIC_API_KEY', 'ANTHROPIC_AUTH_TOKEN', 'ANTHROPIC_BASE_URL', 'CLAUDE_CODE_USE_BEDROCK', 'CLAUDE_CODE_USE_VERTEX', 'CLAUDE_CODE_USE_FOUNDRY']) {
    delete env[k];
  }
  return env;
}

const ALLOWED_KEY_SOURCES = new Set(['none', 'oauth', '/login managed key', undefined]);

/** Push-based async iterable feeding user messages into a streaming-input query. */
class InputQueue implements AsyncIterable<SDKUserMessage> {
  private items: SDKUserMessage[] = [];
  private waiters: Array<(r: IteratorResult<SDKUserMessage>) => void> = [];
  private closed = false;

  push(m: SDKUserMessage): void {
    const w = this.waiters.shift();
    if (w) w({ value: m, done: false });
    else this.items.push(m);
  }

  close(): void {
    this.closed = true;
    for (const w of this.waiters.splice(0)) w({ value: undefined, done: true });
  }

  [Symbol.asyncIterator](): AsyncIterator<SDKUserMessage> {
    return {
      next: () => {
        const item = this.items.shift();
        if (item) return Promise.resolve({ value: item, done: false });
        if (this.closed) return Promise.resolve({ value: undefined, done: true });
        return new Promise((res) => this.waiters.push(res));
      },
    };
  }
}

interface Pending {
  kind: 'permission' | 'question' | 'plan';
  resolve: (r: PermissionResult) => void;
  input: Record<string, unknown>;
  suggestions?: PermissionUpdate[];
  reminder?: NodeJS.Timeout;
  toolName: string;
}

export type SessionState = 'starting' | 'idle' | 'running' | 'waiting' | 'closed';

export interface SessionSummary {
  id: string;
  project: string;
  sdkSessionId?: string;
  title?: string;
  state: SessionState;
  createdAt: number;
  updatedAt: number;
  origin: 'rift' | 'desk';
}

export interface TurnHooks {
  /** Called after each turn with the files that changed during it. */
  onTurnEnd?: (session: Session, changed: git.ChangedFile[]) => void;
}

export class Session {
  readonly id: string;
  sdkSessionId?: string;
  state: SessionState = 'starting';
  model?: string;
  slashCommands: string[] = [];
  private q?: Query;
  private input = new InputQueue();
  readonly pending = new Map<string, Pending>();
  private beforeTree?: string;
  private idleTimer?: NodeJS.Timeout;
  private partialText = new Map<number, string>();

  constructor(
    private mgr: SessionManager,
    readonly project: string,
    opts: { id?: string; resumeSdkId?: string },
  ) {
    this.id = opts.id ?? randomUUID();
    this.sdkSessionId = opts.resumeSdkId;
  }

  private publish(type: string, data: unknown): void {
    this.mgr.bus.publish(type, data, { sessionId: this.id, project: this.project });
  }

  start(): void {
    const cfg = this.mgr.cfg;
    this.q = query({
      prompt: this.input,
      options: {
        cwd: this.project,
        env: subscriptionEnv(),
        // Behave like Claude Code in VS Code: CLAUDE.md, settings, permissions, user plugins & MCP.
        settingSources: ['user', 'project', 'local'],
        systemPrompt: { type: 'preset', preset: 'claude_code' },
        includePartialMessages: true,
        permissionMode: cfg.permissionMode,
        resume: this.sdkSessionId,
        canUseTool: this.canUseTool,
        mcpServers: this.mgr.mcpServer ? { rift: this.mgr.mcpServer(this) } : undefined,
        stderr: (d) => this.mgr.log(`[claude ${this.id.slice(0, 6)}] ${d.trimEnd()}`),
      },
    });
    void this.loop();
    this.setState('idle');
  }

  private setState(s: SessionState): void {
    if (this.state === s) return;
    this.state = s;
    this.publish('session.state', { state: s });
    clearTimeout(this.idleTimer);
    if (s === 'idle') {
      this.idleTimer = setTimeout(() => this.close('idle'), IDLE_CLOSE_MS);
      this.idleTimer.unref();
    }
  }

  async send(text: string, images: Array<{ mediaType: string; data: string }> = []): Promise<void> {
    if (this.state === 'closed') throw new RpcError('SESSION_CLOSED', 'Session closed');
    this.mgr.quota.assertCanSend();
    if (this.state !== 'running' && this.state !== 'waiting') {
      this.beforeTree = await git.snapshot(this.project).catch(() => undefined);
    }
    const content: any[] = images.map((img) => ({
      type: 'image',
      source: { type: 'base64', media_type: img.mediaType, data: img.data },
    }));
    content.push({ type: 'text', text });
    this.publish('user.message', { text, images: images.length });
    this.mgr.touch(this, text);
    this.setState('running');
    this.input.push({ type: 'user', message: { role: 'user', content }, parent_tool_use_id: null } as SDKUserMessage);
  }

  /** The running SDK query (used to read plan usage without spawning another process). */
  get liveQuery(): Query | undefined {
    return this.state === 'closed' ? undefined : this.q;
  }

  async interrupt(): Promise<void> {
    for (const [id, p] of this.pending) this.settle(id, { behavior: 'deny', message: 'Interrupted from Rift', interrupt: true });
    await this.q?.interrupt().catch(() => undefined);
  }

  close(reason = 'closed'): void {
    if (this.state === 'closed') return;
    for (const [id] of this.pending) this.settle(id, { behavior: 'deny', message: 'Session closed', interrupt: true });
    this.input.close();
    this.q?.close();
    clearTimeout(this.idleTimer);
    this.setState('closed');
    this.mgr.forget(this, reason);
  }

  // ---- permissions & interactive tools -------------------------------------------------------

  private canUseTool: CanUseTool = (toolName, input, { signal, suggestions, decisionReason, blockedPath }) =>
    new Promise<PermissionResult>((resolve) => {
      const id = randomUUID();
      const kind: Pending['kind'] = toolName === 'AskUserQuestion' ? 'question' : toolName === 'ExitPlanMode' ? 'plan' : 'permission';
      const p: Pending = { kind, resolve, input, suggestions, toolName };
      this.pending.set(id, p);
      signal.addEventListener('abort', () => this.settle(id, { behavior: 'deny', message: 'Aborted' }), { once: true });
      if (kind === 'question') {
        this.publish('question.request', { id, questions: (input as any).questions ?? [] });
      } else {
        this.publish('permission.request', {
          id,
          kind,
          toolName,
          input: truncateInput(input),
          decisionReason,
          blockedPath,
          canAlways: kind === 'permission' && !!suggestions?.length,
        });
      }
      this.setState('waiting');
      const title = kind === 'question' ? 'Claude has a question' : kind === 'plan' ? 'Plan ready for review' : 'Claude needs approval';
      const click = `rift://w/${encodeURIComponent(this.project)}/chat?session=${this.id}`;
      void this.mgr.notifier.send({ title, body: basename(this.project), click, tags: ['bell'], priority: 4 });
      p.reminder = setTimeout(() => {
        void this.mgr.notifier.send({ title: `Still waiting: ${title.toLowerCase()}`, body: basename(this.project), click, priority: 4 });
      }, PERMISSION_REMINDER_MS);
      p.reminder.unref();
    });

  private settle(id: string, result: PermissionResult): boolean {
    const p = this.pending.get(id);
    if (!p) return false;
    clearTimeout(p.reminder);
    this.pending.delete(id);
    p.resolve(result);
    this.publish('permission.resolved', { id, behavior: result.behavior });
    if (this.pending.size === 0 && this.state === 'waiting') this.setState('running');
    return true;
  }

  respondPermission(id: string, decision: 'allow' | 'always' | 'deny', message?: string): void {
    const p = this.pending.get(id);
    if (!p || p.kind === 'question') throw new RpcError('NOT_FOUND', 'No such pending request');
    if (decision === 'deny') {
      // For a plan, "deny" with a message means "revise": Claude keeps planning with the feedback.
      this.settle(id, { behavior: 'deny', message: message?.trim() || 'The user denied this from Rift.' });
      return;
    }
    this.settle(id, {
      behavior: 'allow',
      updatedInput: p.input,
      updatedPermissions: decision === 'always' ? p.suggestions : undefined,
    });
  }

  answerQuestion(id: string, answers: Record<string, string>): void {
    const p = this.pending.get(id);
    if (!p || p.kind !== 'question') throw new RpcError('NOT_FOUND', 'No such question');
    this.settle(id, { behavior: 'allow', updatedInput: { ...p.input, answers } });
  }

  // ---- message loop --------------------------------------------------------------------------

  private async loop(): Promise<void> {
    try {
      for await (const msg of this.q!) this.handle(msg);
    } catch (e) {
      const text = (e as Error).message ?? String(e);
      if (!this.mgr.quota.onLimitText(text)) this.publish('session.error', { message: text });
    } finally {
      if (this.state !== 'closed') this.close('ended');
    }
  }

  private handle(msg: SDKMessage): void {
    switch (msg.type) {
      case 'system': {
        if (msg.subtype === 'init') {
          if (!ALLOWED_KEY_SOURCES.has(msg.apiKeySource as any)) {
            this.publish('session.error', { message: `Refusing to run: Claude is using ${msg.apiKeySource}, not your subscription login.` });
            this.close('api-key');
            return;
          }
          this.sdkSessionId = msg.session_id;
          this.model = msg.model;
          this.slashCommands = msg.slash_commands;
          this.mgr.recordSdkId(this);
          this.publish('session.init', { sdkSessionId: msg.session_id, model: msg.model, permissionMode: msg.permissionMode, slashCommands: msg.slash_commands, version: msg.claude_code_version });
        }
        return;
      }
      case 'stream_event': {
        const ev: any = msg.event;
        if (msg.parent_tool_use_id) return; // subagent internals
        if (ev.type === 'message_start') this.partialText.clear();
        if (ev.type === 'content_block_delta' && ev.delta?.type === 'text_delta') {
          this.partialText.set(ev.index, (this.partialText.get(ev.index) ?? '') + ev.delta.text);
          this.mgr.bus.publish('assistant.delta', { index: ev.index, text: ev.delta.text }, { sessionId: this.id, project: this.project });
        }
        return;
      }
      case 'assistant': {
        const blocks: any[] = (msg.message as any).content ?? [];
        const text = blocks.filter((b) => b.type === 'text').map((b) => b.text).join('');
        if (msg.error && this.mgr.quota.onAssistantError(msg.error, text)) {
          void this.q?.interrupt().catch(() => undefined);
        }
        for (const b of blocks) {
          if (b.type === 'text' && b.text) this.publish('assistant.message', { id: (msg.message as any).id, text: b.text, subagent: !!msg.parent_tool_use_id });
          if (b.type === 'tool_use') this.publish('tool.start', { id: b.id, name: b.name, input: truncateInput(b.input), subagent: !!msg.parent_tool_use_id });
        }
        return;
      }
      case 'user': {
        const content = (msg.message as any).content;
        if (!Array.isArray(content)) return;
        for (const b of content) {
          if (b.type !== 'tool_result') continue;
          const out = Array.isArray(b.content) ? b.content.filter((c: any) => c.type === 'text').map((c: any) => c.text).join('\n') : String(b.content ?? '');
          this.publish('tool.result', { id: b.tool_use_id, isError: !!b.is_error, output: out.slice(0, MAX_TOOL_OUTPUT), truncated: out.length > MAX_TOOL_OUTPUT });
        }
        return;
      }
      case 'rate_limit_event': {
        if (this.mgr.quota.onRateLimit(msg.rate_limit_info as any)) {
          void this.interrupt();
        }
        return;
      }
      case 'result': {
        const r: any = msg;
        const errText = r.is_error ? [r.result, ...(r.errors ?? [])].filter(Boolean).join('\n') : '';
        if (errText) this.mgr.quota.onLimitText(errText);
        this.publish('turn.result', {
          subtype: r.subtype,
          isError: !!r.is_error,
          error: errText || undefined,
          durationMs: r.duration_ms,
          turns: r.num_turns,
          usage: r.usage ? { input: r.usage.input_tokens, output: r.usage.output_tokens } : undefined,
        });
        void this.finishTurn();
        return;
      }
      default:
        return;
    }
  }

  private async finishTurn(): Promise<void> {
    this.setState('idle');
    let changed: git.ChangedFile[] = [];
    if (this.beforeTree) {
      const after = await git.snapshot(this.project).catch(() => undefined);
      if (after) {
        changed = await git.changesBetween(this.project, this.beforeTree, after).catch(() => []);
        this.publish('turn.changes', { before: this.beforeTree, after, files: changed });
      }
      this.beforeTree = undefined;
    }
    void this.mgr.notifier.send({
      title: 'Claude finished',
      body: `${basename(this.project)}${changed.length ? ` · ${changed.length} file${changed.length === 1 ? '' : 's'} changed` : ''}`,
      click: `rift://w/${encodeURIComponent(this.project)}/chat?session=${this.id}`,
      tags: ['white_check_mark'],
    });
    this.mgr.hooks.onTurnEnd?.(this, changed);
  }

  summary(): SessionSummary {
    const row = this.mgr.db.prepare('SELECT * FROM sessions WHERE id = ?').get(this.id) as any;
    return {
      id: this.id,
      project: this.project,
      sdkSessionId: this.sdkSessionId,
      title: row?.title ?? undefined,
      state: this.state,
      createdAt: row?.created_at ?? Date.now(),
      updatedAt: row?.updated_at ?? Date.now(),
      origin: 'rift',
    };
  }
}

function truncateInput(input: unknown): unknown {
  const s = JSON.stringify(input ?? {});
  if (s.length <= MAX_TOOL_OUTPUT) return input;
  return { _truncated: true, preview: s.slice(0, MAX_TOOL_OUTPUT) };
}

export class SessionManager {
  private live = new Map<string, Session>();
  mcpServer?: (s: Session) => McpSdkServerConfigWithInstance;
  hooks: TurnHooks = {};

  constructor(
    readonly db: DatabaseSync,
    readonly cfg: RiftConfig,
    readonly bus: EventBus,
    readonly quota: QuotaGuard,
    readonly notifier: Notifier,
    readonly log: (s: string) => void = (s) => console.error(s),
  ) {}

  get(id: string): Session {
    const s = this.live.get(id);
    if (!s) throw new RpcError('NOT_FOUND', 'Session is not running');
    return s;
  }

  /** Returns a running session, (re)starting it from the stored SDK session id if needed. */
  ensure(id: string): Session {
    const s = this.live.get(id);
    if (s) return s;
    const row = this.db.prepare('SELECT * FROM sessions WHERE id = ?').get(id) as any;
    if (!row) throw new RpcError('NOT_FOUND', 'Unknown session');
    return this.spawn(row.project, { id, resumeSdkId: row.sdk_session_id ?? undefined });
  }

  /** New session, or resume a desk (VS Code / CLI) session by its SDK id. */
  start(project: string, resumeSdkId?: string): Session {
    if (resumeSdkId) {
      const existing = this.db.prepare('SELECT id FROM sessions WHERE sdk_session_id = ?').get(resumeSdkId) as any;
      if (existing) return this.ensure(existing.id);
    }
    const s = this.spawn(project, { resumeSdkId });
    return s;
  }

  private spawn(project: string, opts: { id?: string; resumeSdkId?: string }): Session {
    const s = new Session(this, project, opts);
    const now = Date.now();
    this.db
      .prepare('INSERT INTO sessions(id, project, sdk_session_id, created_at, updated_at, resumed_from_desk) VALUES(?, ?, ?, ?, ?, ?) ON CONFLICT(id) DO NOTHING')
      .run(s.id, project, opts.resumeSdkId ?? null, now, now, opts.resumeSdkId && !opts.id ? 1 : 0);
    this.live.set(s.id, s);
    s.start();
    return s;
  }

  touch(s: Session, firstPrompt?: string): void {
    this.db.prepare('UPDATE sessions SET updated_at = ?, title = COALESCE(title, ?) WHERE id = ?').run(Date.now(), firstPrompt?.slice(0, 80) ?? null, s.id);
  }

  recordSdkId(s: Session): void {
    this.db.prepare('UPDATE sessions SET sdk_session_id = ?, updated_at = ? WHERE id = ?').run(s.sdkSessionId ?? null, Date.now(), s.id);
  }

  forget(s: Session, _reason: string): void {
    this.live.delete(s.id);
  }

  /** Rift sessions for the project plus sessions started at the desk (VS Code / CLI). */
  /**
   * One history per folder, the same one VS Code / the CLI see: Claude Code's own session store
   * is the source of truth (with its titles). Rift-started sessions keep their Rift id and live
   * state; sessions that have no transcript yet (just started) are added from Rift's DB.
   */
  async list(project: string): Promise<SessionSummary[]> {
    const rows = this.db.prepare('SELECT * FROM sessions WHERE project = ? ORDER BY updated_at DESC LIMIT 100').all(project) as any[];
    const bySdk = new Map(rows.filter((r) => r.sdk_session_id).map((r) => [r.sdk_session_id as string, r]));
    let infos: Awaited<ReturnType<typeof listSessions>> = [];
    try {
      infos = await listSessions({ dir: project, limit: 50 });
    } catch {
      /* best effort: fall back to Rift's own list */
    }
    const seen = new Set<string>();
    const out: SessionSummary[] = infos.map((i) => {
      const r = bySdk.get(i.sessionId);
      if (r) seen.add(r.id);
      return {
        id: r?.id ?? `desk:${i.sessionId}`,
        project,
        sdkSessionId: i.sessionId,
        title: i.customTitle ?? i.summary ?? i.firstPrompt ?? r?.title ?? undefined,
        state: (r && this.live.get(r.id)?.state) || 'closed',
        createdAt: r?.created_at ?? i.lastModified,
        updatedAt: Math.max(i.lastModified, r?.updated_at ?? 0),
        origin: r && !rowIsDeskResume(r) ? 'rift' : 'desk',
      };
    });
    for (const r of rows) {
      if (seen.has(r.id) || (r.sdk_session_id && infos.some((i) => i.sessionId === r.sdk_session_id))) continue;
      const live = this.live.get(r.id);
      if (!live && !r.title) continue; // never used: hide
      out.push({ id: r.id, project, sdkSessionId: r.sdk_session_id ?? undefined, title: r.title ?? undefined, state: live?.state ?? 'closed', createdAt: r.created_at, updatedAt: r.updated_at, origin: 'rift' });
    }
    return out.sort((a, b) => b.updatedAt - a.updatedAt);
  }

  /**
   * The conversation so far, read from Claude Code's transcript (so turns typed in VS Code or the
   * terminal show up too), flattened into chat items for the phone.
   */
  async transcript(id: string): Promise<TranscriptItem[]> {
    const row = this.db.prepare('SELECT * FROM sessions WHERE id = ?').get(id) as any;
    const sdkId: string | undefined = id.startsWith('desk:') ? id.slice(5) : (row?.sdk_session_id ?? this.live.get(id)?.sdkSessionId);
    if (!sdkId) return [];
    const msgs = await getSessionMessages(sdkId, { dir: row?.project }).catch(() => []);
    return transcriptItems(msgs as any[]);
  }

  liveSessions(): Session[] {
    return [...this.live.values()];
  }

  closeAll(): void {
    for (const s of this.live.values()) s.close('shutdown');
  }
}

/** A Rift row created by resuming a desk session (sdk id known at creation) counts as a desk session. */
function rowIsDeskResume(r: any): boolean {
  return !!r.resumed_from_desk;
}

export interface TranscriptItem {
  kind: 'user' | 'assistant' | 'tool';
  text?: string;
  id?: string;
  name?: string;
  input?: unknown;
  output?: string;
  isError?: boolean;
}

const MAX_TRANSCRIPT_ITEMS = 600;

/** Converts SDK SessionMessages into flat chat items (text, tool calls with their results). */
export function transcriptItems(msgs: Array<{ type: string; message: any; parent_tool_use_id: string | null }>): TranscriptItem[] {
  const items: TranscriptItem[] = [];
  const tools = new Map<string, TranscriptItem>();
  for (const m of msgs) {
    if (m.parent_tool_use_id) continue; // subagent internals
    const content = m.message?.content;
    if (m.type === 'user') {
      if (typeof content === 'string') {
        const t = cleanUserText(content);
        if (t) items.push({ kind: 'user', text: t });
        continue;
      }
      for (const b of Array.isArray(content) ? content : []) {
        if (b.type === 'text') {
          const t = cleanUserText(b.text ?? '');
          if (t) items.push({ kind: 'user', text: t });
        } else if (b.type === 'tool_result') {
          const tool = tools.get(b.tool_use_id);
          if (!tool) continue;
          const out = Array.isArray(b.content) ? b.content.filter((c: any) => c.type === 'text').map((c: any) => c.text).join('\n') : String(b.content ?? '');
          tool.output = out.slice(0, MAX_TOOL_OUTPUT);
          tool.isError = !!b.is_error;
        }
      }
    } else if (m.type === 'assistant') {
      for (const b of Array.isArray(content) ? content : []) {
        if (b.type === 'text' && b.text?.trim()) items.push({ kind: 'assistant', text: b.text });
        if (b.type === 'tool_use') {
          const it: TranscriptItem = { kind: 'tool', id: b.id, name: b.name, input: truncateInput(b.input) };
          tools.set(b.id, it);
          items.push(it);
        }
      }
    }
  }
  return items.slice(-MAX_TRANSCRIPT_ITEMS);
}

/** Drops harness-injected content (system reminders, local command echoes) from user text. */
function cleanUserText(t: string): string {
  const stripped = t
    .replace(/<system-reminder>[\s\S]*?<\/system-reminder>/g, '')
    .replace(/<local-command-(stdout|stderr|caveat)>[\s\S]*?<\/local-command-\1>/g, '')
    .trim();
  const cmd = /<command-name>([^<]*)<\/command-name>/.exec(stripped);
  if (cmd) {
    const args = /<command-args>([^<]*)<\/command-args>/.exec(stripped)?.[1]?.trim();
    return `${cmd[1].trim()}${args ? ' ' + args : ''}`;
  }
  if (/^<[a-z-]+>[\s\S]*<\/[a-z-]+>$/.test(stripped)) return ''; // other wrapped harness content
  return stripped;
}
