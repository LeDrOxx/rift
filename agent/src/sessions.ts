import { randomUUID } from 'node:crypto';
import { basename } from 'node:path';
import type { DatabaseSync } from 'node:sqlite';
import {
  query,
  listSessions,
  getSessionMessages,
  type CanUseTool,
  type McpSdkServerConfigWithInstance,
  type ModelInfo,
  type Options,
  type PermissionResult,
  type PermissionUpdate,
  type Query,
  type SDKMessage,
  type SDKUserMessage,
} from '@anthropic-ai/claude-agent-sdk';
import { EFFORT_LEVELS, PERMISSION_MODES, pinModel, saveConfig, type EffortSetting, type PermissionModeSetting, type RiftConfig } from './config.js';
import type { EventBus } from './events.js';
import * as git from './git.js';
import type { Notifier } from './notify.js';
import type { QuotaGuard } from './quota.js';
import { RpcError } from './rpcError.js';
import { toolEnv } from './proc.js';

const PERMISSION_REMINDER_MS = 10 * 60_000;
const IDLE_CLOSE_MS = 30 * 60_000;
const MAX_TOOL_OUTPUT = 20_000;
const MAX_ATTACHMENTS = 10;

/** Env for the Claude process: the Mac's logged-in subscription only, never API keys or 3P providers. */
export function subscriptionEnv(base: NodeJS.ProcessEnv = toolEnv()): Record<string, string> {
  const env: Record<string, string> = {};
  for (const [k, v] of Object.entries(base)) if (v !== undefined) env[k] = v;
  // All ANTHROPIC_* (keys, base URL, and model overrides such as ANTHROPIC_MODEL or
  // ANTHROPIC_DEFAULT_OPUS_MODEL that would silently change what a pinned session runs).
  for (const k of Object.keys(env)) if (k.startsWith('ANTHROPIC_')) delete env[k];
  for (const k of ['CLAUDE_CODE_USE_BEDROCK', 'CLAUDE_CODE_USE_VERTEX', 'CLAUDE_CODE_USE_FOUNDRY', 'CLAUDE_CODE_SUBAGENT_MODEL']) {
    delete env[k];
  }
  return env;
}

export interface ModelCost {
  model: string;
  input: number;
  output: number;
  cacheRead: number;
  cacheWrite: number;
  costUsd: number;
}

/**
 * Session totals from a result message. `total_cost_usd` and `modelUsage` are cumulative for the
 * query (all turns, subagents and compaction), unlike `usage`, which is the main loop's last turn.
 */
export function costSummary(r: { total_cost_usd?: number; modelUsage?: Record<string, any> }): { costUsd?: number; models: ModelCost[]; line: string } {
  const models: ModelCost[] = Object.entries(r.modelUsage ?? {}).map(([model, u]) => ({
    model,
    input: u.inputTokens ?? 0,
    output: u.outputTokens ?? 0,
    cacheRead: u.cacheReadInputTokens ?? 0,
    cacheWrite: u.cacheCreationInputTokens ?? 0,
    costUsd: u.costUSD ?? 0,
  }));
  const per = models.map((m) => `${m.model} in=${m.input} out=${m.output} cr=${m.cacheRead} cw=${m.cacheWrite}`).join('; ');
  const costUsd = typeof r.total_cost_usd === 'number' ? r.total_cost_usd : undefined;
  return { costUsd, models, line: `session~$${(costUsd ?? 0).toFixed(4)} ${per}` };
}

/**
 * The picker list keyed by pinned IDs (the values sessions store), so `settings.model` matches an
 * entry. Aliases become their pinned ID; "Default" is dropped when it duplicates a named model.
 */
export function pinnedModelList(models: ModelInfo[]): ModelInfo[] {
  const out = new Map<string, ModelInfo>();
  const fromDefault = new Set<string>();
  for (const m of models) {
    const value = pinModel(m.value);
    if (out.has(value) && !fromDefault.has(value)) continue;
    if (m.value === 'default') {
      if (out.has(value)) continue;
      fromDefault.add(value);
    } else fromDefault.delete(value);
    out.set(value, { ...m, value });
  }
  return [...out.values()];
}

/** Cost and scope limits applied to every Rift session (and to dev/usage-compare.mts). */
export function sessionGuardrails(cfg: RiftConfig): Pick<Options, 'model' | 'effort' | 'maxTurns' | 'tools' | 'strictMcpConfig' | 'maxBudgetUsd'> {
  return {
    model: pinModel(cfg.model),
    effort: cfg.effort,
    maxTurns: cfg.maxTurns,
    tools: cfg.tools,
    strictMcpConfig: !cfg.extraMcp,
    maxBudgetUsd: cfg.maxBudgetUsd,
  };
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
  settings?: SessionSettings;
}

/** What the composer's model / effort / mode pickers show. */
export interface SessionSettings {
  /** Model picked for the session (alias like `opus`, or an id); unset = Claude Code's default. */
  model?: string;
  /** The concrete model Claude Code reported running (e.g. `claude-opus-5-5`). */
  activeModel?: string;
  /** Effort level; unset = the model's default. */
  effort?: EffortSetting;
  permissionMode: string;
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
  activeModel?: string;
  effort?: EffortSetting;
  permissionMode: string;
  slashCommands: string[] = [];
  /** Commands bound to the terminal UI (statusline, exit…): hidden from Rift's command menus. */
  private terminalCommands = new Set<string>();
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
    this.model = mgr.cfg.model;
    this.effort = mgr.cfg.effort;
    this.permissionMode = mgr.cfg.permissionMode;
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
        ...sessionGuardrails(cfg),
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

  async send(text: string, images: Array<{ mediaType: string; data: string }> = [], files: git.Attachment[] = []): Promise<void> {
    if (this.state === 'closed') throw new RpcError('SESSION_CLOSED', 'Session closed');
    this.mgr.quota.assertCanSend();
    // Read attachments up front so a bad path fails the send instead of reaching Claude.
    const attached = files.slice(0, MAX_ATTACHMENTS).map((f) => git.readAttachment(this.project, f));
    if (this.state !== 'running' && this.state !== 'waiting') {
      this.beforeTree = await git.snapshot(this.project).catch(() => undefined);
    }
    const content: any[] = images.map((img) => ({
      type: 'image',
      source: { type: 'base64', media_type: img.mediaType, data: img.data },
    }));
    if (attached.length) content.push({ type: 'text', text: attached.map(attachmentText).join('\n\n') });
    // An image-only message has no text; the API rejects empty text blocks.
    if (text.trim() || !content.length) content.push({ type: 'text', text });
    const fileLabels = attached.map((a) => (a.lines ? `${a.path}#${a.lines}` : a.path));
    this.publish('user.message', { text, images: images.length, files: fileLabels.length ? fileLabels : undefined });
    this.mgr.touch(this, text);
    this.setState('running');
    this.input.push({ type: 'user', message: { role: 'user', content }, parent_tool_use_id: null } as SDKUserMessage);
  }

  settings(): SessionSettings {
    return { model: this.model, activeModel: this.activeModel, effort: this.effort, permissionMode: this.permissionMode };
  }

  private publishSettings(): void {
    this.publish('session.settings', this.settings());
  }

  /**
   * Live-switches model, effort or permission mode (the composer pickers). Model and effort are
   * also remembered as the defaults for new sessions, like Claude Code's own pickers.
   */
  async configure(p: { model?: string | null; effort?: string | null; permissionMode?: string }): Promise<SessionSettings> {
    if (this.state === 'closed' || !this.q) throw new RpcError('SESSION_CLOSED', 'Session closed');
    const cfg = this.mgr.cfg;
    let save = false;
    if (p.permissionMode !== undefined) {
      if (!PERMISSION_MODES.includes(p.permissionMode as PermissionModeSetting)) throw new RpcError('BAD_MODE', `Unknown mode ${p.permissionMode}`);
      await this.q.setPermissionMode(p.permissionMode as PermissionModeSetting);
      this.permissionMode = p.permissionMode;
    }
    if (p.model !== undefined) {
      const model = pinModel(p.model ? String(p.model) : undefined);
      if (!/^[\w.\-\[\]:]{1,100}$/.test(model)) throw new RpcError('BAD_MODEL', 'Bad model name');
      await this.q.setModel(model);
      this.model = model;
      cfg.model = model;
      save = true;
    }
    if (p.effort !== undefined) {
      const effort = p.effort ? (String(p.effort) as EffortSetting) : undefined;
      if (effort && !EFFORT_LEVELS.includes(effort)) throw new RpcError('BAD_EFFORT', `Unknown effort ${p.effort}`);
      await this.q.applyFlagSettings({ effortLevel: effort ?? null });
      this.effort = effort;
      cfg.effort = effort;
      save = true;
    }
    if (save) saveConfig(cfg);
    this.publishSettings();
    return this.settings();
  }

  /**
   * Slash commands (built-ins, skills, plugin and project commands) with descriptions, straight
   * from the running Claude Code, so the menu works before the first turn too.
   */
  async commands(): Promise<Array<{ name: string; description: string; argumentHint: string }>> {
    if (!this.q || this.state === 'closed') return [];
    const list = await this.q.supportedCommands();
    return list
      .filter((c) => !this.terminalCommands.has(c.name))
      .map((c) => ({ name: c.name, description: c.description ?? '', argumentHint: c.argumentHint ?? '' }))
      // built-ins and your own skills first, then namespaced plugin commands
      .sort((a, b) => Number(a.name.includes(':')) - Number(b.name.includes(':')) || a.name.localeCompare(b.name));
  }

  /** Models this account can use, with their effort levels (from the running Claude Code). */
  async models(): Promise<ModelInfo[]> {
    if (!this.q) return [];
    return pinnedModelList(await this.mgr.cachedModels(() => this.q!.supportedModels()));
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
          this.activeModel = msg.model;
          this.permissionMode = msg.permissionMode;
          this.slashCommands = msg.slash_commands;
          this.terminalCommands = new Set(msg.terminal_slash_commands ?? []);
          this.mgr.recordSdkId(this);
          this.publish('session.init', { sdkSessionId: msg.session_id, model: msg.model, permissionMode: msg.permissionMode, slashCommands: msg.slash_commands, version: msg.claude_code_version });
          this.publishSettings();
        } else if (msg.subtype === 'status' && msg.permissionMode && msg.permissionMode !== this.permissionMode) {
          // Claude changed mode itself (e.g. an approved plan leaves plan mode).
          this.permissionMode = msg.permissionMode;
          this.publishSettings();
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
        const guard = r.subtype === 'error_max_turns'
          ? `Stopped after ${r.num_turns} turns (limit ${this.mgr.cfg.maxTurns}). Send a message to continue.`
          : r.subtype === 'error_max_budget_usd' ? 'Stopped: this session reached its cost limit.' : '';
        const cost = costSummary(r);
        this.mgr.log(`[claude ${this.id.slice(0, 6)}] ${r.subtype} turns=${r.num_turns} ${cost.line}`);
        this.publish('turn.result', {
          subtype: r.subtype,
          isError: !!r.is_error,
          error: guard || errText || undefined,
          durationMs: r.duration_ms,
          turns: r.num_turns,
          usage: r.usage ? { input: r.usage.input_tokens, output: r.usage.output_tokens } : undefined,
          costUsd: cost.costUsd,
          models: cost.models,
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
      settings: this.settings(),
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
  private modelCache?: { at: number; models: ModelInfo[] };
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

  async cachedModels(load: () => Promise<ModelInfo[]>): Promise<ModelInfo[]> {
    if (this.modelCache && Date.now() - this.modelCache.at < 10 * 60_000) return this.modelCache.models;
    const models = await load();
    this.modelCache = { at: Date.now(), models };
    return models;
  }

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
  /** Files attached to a user message. */
  files?: string[];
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
      const blocks = typeof content === 'string' ? [{ type: 'text', text: content }] : Array.isArray(content) ? content : [];
      const files: string[] = [];
      for (const b of blocks) {
        if (b.type === 'text') {
          files.push(...attachedPaths(b.text ?? ''));
          const t = cleanUserText(b.text ?? '');
          if (t) items.push({ kind: 'user', text: t, files: files.length ? files.splice(0) : undefined });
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
    .replace(/<rift-attachment[^>]*>[\s\S]*?<\/rift-attachment>/g, '')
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

/** One attached file as a prompt block; stripped back out of the chat by `cleanUserText`. */
function attachmentText(a: { path: string; lines?: string; body: string }): string {
  const attr = (v: string) => v.replace(/[&"<>]/g, (c) => `&#${c.charCodeAt(0)};`);
  return `<rift-attachment path="${attr(a.path)}"${a.lines ? ` lines="${a.lines}"` : ''}>\nThe user attached ${a.path}${a.lines ? ` (lines ${a.lines})` : ''}:\n${a.body}\n</rift-attachment>`;
}

function attachedPaths(t: string): string[] {
  const out: string[] = [];
  for (const m of t.matchAll(/<rift-attachment path="([^"]*)"(?: lines="([^"]*)")?>/g)) {
    const path = m[1].replace(/&#(\d+);/g, (_, n) => String.fromCharCode(Number(n)));
    out.push(m[2] ? `${path}#${m[2]}` : path);
  }
  return out;
}
