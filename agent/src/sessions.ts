import { createHash, randomUUID } from 'node:crypto';
import { basename } from 'node:path';
import type { DatabaseSync } from 'node:sqlite';
import {
  query,
  listSessions,
  getSessionMessages,
  type CanUseTool,
  type HookJSONOutput,
  type McpSdkServerConfigWithInstance,
  type ModelInfo,
  type Options,
  type PermissionResult,
  type PermissionUpdate,
  type Query,
  type SDKMessage,
  type SDKUserMessage,
} from '@anthropic-ai/claude-agent-sdk';
import { EFFORT_LEVELS, PERMISSION_MODES, learnModelAliases, pinModel, saveConfig, type EffortSetting, type PermissionModeSetting, type RiftConfig } from './config.js';
import { ConnectorCache, discoverConnectors } from './connectors.js';
import type { EventBus } from './events.js';
import * as git from './git.js';
import type { Notifier } from './notify.js';
import type { QuotaGuard } from './quota.js';
import { bashMayWrite, patchFromInput, patchFromResult, patchFromUnified, type FilePatch } from './patch.js';
import { RpcError } from './rpcError.js';
import { homeDir } from './paths.js';
import { toolEnv } from './proc.js';
import { claudeAvailable, claudeExecOption } from './claudeBin.js';

/** Every Rift chat puts copy and share buttons on quotes, so messages to send must be written as quotes. */
export const QUOTE_MESSAGES =
  'Whenever you write text for the user to send or paste somewhere else (a chat message, reply, email, comment, post or description), '
  + 'put exactly that text, and nothing else, in its own Markdown blockquote: the app shows copy and share buttons on quotes. '
  + 'Keep commands and code in fenced code blocks, which have their own copy button.';

const PERMISSION_REMINDER_MS = 10 * 60_000;
const IDLE_CLOSE_MS = 30 * 60_000;
const MAX_TOOL_OUTPUT = 20_000;
/** Files with diffs shown for one Bash command (the rest are counted). */
const MAX_BASH_FILES = 10;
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
export type StopReason = 'user' | 'limit';

/**
 * How a turn that didn't finish is described to people (clients show it after "Stopped: ").
 * Claude Code reports an interrupted turn as an error with an internal `[ede_diagnostic] …` line;
 * those lines only go to the log. `stopped` marks a turn the user ended, which isn't a failure.
 */
export function turnEnd(r: { subtype: string; is_error?: boolean; result?: string; errors?: string[]; num_turns?: number }, stopping: StopReason | undefined, maxTurns: number): { error?: string; stopped?: true } {
  if (r.subtype === 'error_max_turns') return { error: `the limit of ${maxTurns} turns was reached. Send a message to continue.` };
  if (r.subtype === 'error_max_budget_usd') return { error: 'this session reached its cost limit.' };
  if (!r.is_error) return {};
  if (stopping === 'user') return { stopped: true, error: 'you stopped this reply.' };
  if (stopping === 'limit') return { error: 'your Claude plan limit was reached.' };
  const text = [r.result, ...(r.errors ?? [])]
    .flatMap((t) => (t ?? '').split('\n'))
    .filter((l) => l.trim() && !l.trimStart().startsWith('[ede_diagnostic]'))
    .join('\n');
  return { error: text || 'something interrupted Claude. Send a message to continue.' };
}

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
  learnModelAliases(models);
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
  // Outside MCP servers stay deferred only while ToolSearch is available. Without it Claude Code
  // sends every tool schema on every request (~70k tokens with ClickUp + Gmail connected).
  let tools = (cfg.connectors || cfg.extraMcp) && !cfg.tools.includes('ToolSearch') ? [...cfg.tools, 'ToolSearch'] : cfg.tools;
  // Subagents are on by default (setting can turn them off to save tokens); the setting adds the Agent tool.
  if (cfg.subagents && !tools.includes('Agent')) tools = [...tools, 'Agent'];
  return {
    model: pinModel(cfg.model),
    effort: cfg.effort,
    maxTurns: cfg.maxTurns,
    tools,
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

/** Modes a plan can be approved into (not `plan` itself). */
const PLAN_EXIT_MODES: readonly PermissionModeSetting[] = ['default', 'acceptEdits', 'auto'];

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
  /**
   * A free chat in the home folder rather than a project. No working-tree snapshots there: `git
   * add -A` over all of ~ (a dotfiles repo, say) would be slow and pointless.
   */
  readonly general: boolean;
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
  /** Why Rift is ending the current turn early, if it is. */
  private stopping?: StopReason;
  private idleTimer?: NodeJS.Timeout;
  private partialText = new Map<number, string>();

  constructor(
    private mgr: SessionManager,
    readonly project: string,
    opts: { id?: string; resumeSdkId?: string },
  ) {
    this.id = opts.id ?? randomUUID();
    this.general = project === homeDir();
    this.sdkSessionId = opts.resumeSdkId;
    this.model = mgr.cfg.model;
    this.effort = mgr.cfg.effort;
    this.permissionMode = mgr.cfg.permissionMode;
  }

  private publish(type: string, data: unknown): void {
    this.mgr.bus.publish(type, data, { sessionId: this.id, project: this.project });
  }

  /** Where a notification about this session opens in the phone app. */
  private link(): string {
    return this.general ? `rift://chat?session=${this.id}` : `rift://w/${encodeURIComponent(this.project)}/chat?session=${this.id}`;
  }

  /** Generic notification body: the folder name, or "Chat" for a free chat. */
  private place(): string {
    return this.general ? 'Chat' : basename(this.project);
  }

  /**
   * Starts Claude Code for this session. Without Claude Code on the computer the session stays
   * idle with no query (history still opens) and `send` starts it once Claude Code is there. A
   * launch that throws leaves it idle too, never stuck in `starting`.
   */
  start(): void {
    if (!claudeAvailable()) return this.setState('idle');
    try {
      this.startQuery();
    } catch (e) {
      const message = (e as Error).message ?? String(e);
      this.mgr.log(`[claude ${this.id.slice(0, 6)}] could not start: ${message}`);
      this.q = undefined;
      this.publish('session.error', { message: `Could not start Claude Code: ${message}` });
      this.setState('idle');
    }
  }

  private startQuery(): void {
    const cfg = this.mgr.cfg;
    const connectors = cfg.connectors ? this.mgr.connectors.current() : undefined;
    this.q = query({
      prompt: this.input,
      options: {
        ...claudeExecOption(),
        cwd: this.project,
        env: subscriptionEnv(),
        // Behave like Claude Code in VS Code: CLAUDE.md, settings, permissions, user plugins & MCP.
        settingSources: ['user', 'project', 'local'],
        systemPrompt: { type: 'preset', preset: 'claude_code', append: QUOTE_MESSAGES },
        includePartialMessages: true,
        permissionMode: cfg.permissionMode,
        ...sessionGuardrails(cfg),
        resume: this.sdkSessionId,
        canUseTool: this.canUseTool,
        // Snapshots around Bash commands that may write, to show which files they changed.
        hooks: {
          PreToolUse: [{ matcher: 'Bash', hooks: [(i, id) => this.beforeBash(i, id)] }],
          PostToolUse: [{ matcher: 'Bash', hooks: [(i, id) => this.afterBash(id)] }],
          PostToolUseFailure: [{ matcher: 'Bash', hooks: [(i, id) => this.afterBash(id)] }],
        },
        mcpServers: { ...connectors, ...(this.mgr.mcpServer ? { rift: this.mgr.mcpServer(this) } : {}) },
        stderr: (d) => this.mgr.log(`[claude ${this.id.slice(0, 6)}] ${d.trimEnd()}`),
      },
    });
    // First session after the agent starts: add the connectors once discovery finishes.
    if (cfg.connectors && !connectors) {
      void this.mgr.connectors.refresh().then((c) => {
        if (this.state !== 'closed' && this.q && Object.keys(c).length) return this.q.setMcpServers(c);
      }).catch((e) => this.mgr.log(`[claude ${this.id.slice(0, 6)}] connectors: ${e?.message ?? e}`));
    }
    this.mgr.log(`[claude ${this.id.slice(0, 6)}] start model=${pinModel(cfg.model)} effort=${cfg.effort ?? 'auto'}${this.sdkSessionId ? ' (resume)' : ''}`);
    void this.loop();
    // Learn what the aliases point to now (new model generations) for the picker and later sessions.
    void this.models().catch(() => {});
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

  async send(text: string, images: Upload[] = [], files: git.Attachment[] = [], uploads: Upload[] = []): Promise<void> {
    if (this.state === 'closed') throw new RpcError('SESSION_CLOSED', 'Session closed');
    this.mgr.quota.assertCanSend();
    if (!this.q) {
      if (!claudeAvailable()) throw new RpcError('NO_CLAUDE', "Claude Code isn't installed on this computer. Install it and sign in to chat; devices and previews work without it.");
      this.start();
      if (!this.q) throw new RpcError('CLAUDE_FAILED', 'Claude Code could not be started. Open the Rift desktop app and run Setup to check it.');
    }
    // Read attachments up front so a bad path or upload fails the send instead of reaching Claude.
    const attached = files.slice(0, MAX_ATTACHMENTS).map((f) => git.readAttachment(this.project, f));
    const phone = uploadBlocks(images, uploads);
    if (!this.general && this.state !== 'running' && this.state !== 'waiting') {
      this.beforeTree = await git.snapshot(this.project).catch(() => undefined);
    }
    const content: any[] = [...phone.blocks];
    if (attached.length) content.push({ type: 'text', text: attached.map(attachmentText).join('\n\n') });
    // An attachment-only message has no text; the API rejects empty text blocks.
    if (text.trim() || !content.length) content.push({ type: 'text', text });
    const fileLabels = attached.map((a) => (a.lines ? `${a.path}#${a.lines}` : a.path));
    const atts = blockAttachments(content);
    for (const a of atts) this.mgr.attachments.put(a);
    this.publish('user.message', {
      text,
      images: phone.images,
      files: fileLabels.length ? fileLabels : undefined,
      uploads: phone.names.length ? phone.names : undefined,
      attachments: atts.length ? atts.map(attachmentRef) : undefined,
    });
    this.mgr.touch(this, text);
    if (this.state === 'idle') this.stopping = undefined;
    this.setState('running');
    this.input.push({ type: 'user', message: { role: 'user', content }, parent_tool_use_id: null } as SDKUserMessage);
  }

  settings(): SessionSettings {
    return { model: this.model, activeModel: this.activeModel, effort: this.effort, permissionMode: this.permissionMode };
  }

  private publishSettings(): void {
    this.publish('session.settings', this.settings());
  }

  /** Switches the running Claude's effort; takes effect from its next request. */
  private async applyEffort(effort: EffortSetting | undefined): Promise<void> {
    if (this.state === 'closed' || !this.q) return;
    await this.q.applyFlagSettings({ effortLevel: effort ?? null });
    this.effort = effort;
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
      await this.applyEffort(effort);
      cfg.effort = effort;
      save = true;
      // One effort everywhere: other open sessions follow, so no picker shows a stale value and new
      // sessions start with exactly what the picker shows.
      for (const other of this.mgr.liveSessions()) {
        if (other !== this && other.effort !== effort) {
          await other.applyEffort(effort).then(() => other.publishSettings(), (e) => this.mgr.log(`[claude ${other.id.slice(0, 6)}] effort change failed: ${(e as Error).message}`));
        }
      }
      this.mgr.log(`[claude ${this.id.slice(0, 6)}] effort=${effort ?? 'auto'} (all sessions)`);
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

  async interrupt(reason: StopReason = 'user'): Promise<void> {
    this.stopping = reason;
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

  // ---- files changed by Bash -------------------------------------------------------------------

  /** Working-tree snapshot taken before each writing Bash command, by tool call id. */
  private bashBefore = new Map<string, Promise<string | undefined>>();

  private async beforeBash(input: unknown, id: string | undefined): Promise<HookJSONOutput> {
    const cmd = String((input as any)?.tool_input?.command ?? '');
    if (id && !this.general && bashMayWrite(cmd)) {
      const snap = git.snapshot(this.project).catch(() => undefined);
      this.bashBefore.set(id, snap);
      await snap;
    }
    return {};
  }

  private async afterBash(id: string | undefined): Promise<HookJSONOutput> {
    const before = id ? this.bashBefore.get(id) : undefined;
    if (!id || !before) return {};
    this.bashBefore.delete(id);
    const from = await before;
    // Snapshot now, before the next tool runs; the diffs can follow in the background.
    const to = from ? await git.snapshot(this.project).catch(() => undefined) : undefined;
    if (from && to && from !== to) void this.publishBashFiles(id, from, to);
    return {};
  }

  private async publishBashFiles(id: string, from: string, to: string): Promise<void> {
    try {
      const changed = await git.changesBetween(this.project, from, to);
      if (!changed.length) return;
      const files: FilePatch[] = [];
      for (const f of changed.slice(0, MAX_BASH_FILES)) {
        const d = await git.fileDiff(this.project, f.path, from, to).catch(() => undefined);
        const p = patchFromUnified(f.path, d?.diff ?? '');
        files.push({ ...p, added: f.added ?? p.added, removed: f.removed ?? p.removed, ...(f.status === 'A' ? { created: true } : {}), ...(f.status === 'D' ? { deleted: true } : {}) });
      }
      this.publish('tool.files', { id, files, more: Math.max(0, changed.length - MAX_BASH_FILES) || undefined });
    } catch (e) {
      this.mgr.log(`[claude ${this.id.slice(0, 6)}] bash files: ${(e as Error).message}`);
    }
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
          patch: patchFromInput(toolName, input, this.project),
          decisionReason,
          blockedPath,
          canAlways: kind === 'permission' && !!suggestions?.length,
        });
      }
      this.setState('waiting');
      const title = kind === 'question' ? 'Claude has a question' : kind === 'plan' ? 'Plan ready for review' : 'Claude needs approval';
      const click = this.link();
      void this.mgr.notifier.send({ title, body: this.place(), click, tags: ['bell'], priority: 4 });
      p.reminder = setTimeout(() => {
        void this.mgr.notifier.send({ title: `Still waiting: ${title.toLowerCase()}`, body: this.place(), click, priority: 4 });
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

  /**
   * `mode` (plans only) is the permission mode Claude continues in once the plan is approved, like
   * Claude Code's "Yes, and auto-accept edits" / "Yes, and manually approve edits".
   */
  respondPermission(id: string, decision: 'allow' | 'always' | 'deny', message?: string, mode?: string): void {
    const p = this.pending.get(id);
    if (!p || p.kind === 'question') throw new RpcError('NOT_FOUND', 'No such pending request');
    if (decision === 'deny') {
      // For a plan, "deny" with a message means "revise": Claude keeps planning with the feedback.
      this.settle(id, { behavior: 'deny', message: message?.trim() || 'The user denied this from Rift.' });
      return;
    }
    let updatedPermissions = decision === 'always' ? p.suggestions : undefined;
    if (p.kind === 'plan' && mode !== undefined) {
      if (!PLAN_EXIT_MODES.includes(mode as PermissionModeSetting)) throw new RpcError('BAD_MODE', `Unknown mode ${mode}`);
      updatedPermissions = [{ type: 'setMode', mode: mode as PermissionModeSetting, destination: 'session' }];
    }
    this.settle(id, { behavior: 'allow', updatedInput: p.input, updatedPermissions });
  }

  /** The user skipped a question: Claude carries on without an answer. */
  declineQuestion(id: string): void {
    const p = this.pending.get(id);
    if (!p || p.kind !== 'question') throw new RpcError('NOT_FOUND', 'No such question');
    this.settle(id, { behavior: 'deny', message: 'The user skipped this question; continue with your best judgment.' });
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
          this.stopping = 'limit';
          void this.q?.interrupt().catch(() => undefined);
        }
        for (const b of blocks) {
          if (b.type === 'text' && b.text) this.publish('assistant.message', { id: (msg.message as any).id, text: b.text, subagent: !!msg.parent_tool_use_id });
          if (b.type === 'tool_use') {
            this.publish('tool.start', {
              id: b.id,
              name: b.name,
              input: truncateInput(b.input),
              patch: patchFromInput(b.name, b.input, this.project),
              subagent: !!msg.parent_tool_use_id,
              parentId: msg.parent_tool_use_id ?? undefined,
              // A subagent's step carries the model that subagent runs on.
              model: msg.parent_tool_use_id ? (msg.message as any).model : undefined,
            });
          }
        }
        return;
      }
      case 'user': {
        const content = (msg.message as any).content;
        if (!Array.isArray(content)) return;
        const results = content.filter((b: any) => b.type === 'tool_result');
        // The structured result belongs to the message's tool call only when there's exactly one.
        const patch = results.length === 1 && !results[0].is_error ? patchFromResult((msg as any).tool_use_result, this.project) : undefined;
        for (const b of results) {
          const out = Array.isArray(b.content) ? b.content.filter((c: any) => c.type === 'text').map((c: any) => c.text).join('\n') : String(b.content ?? '');
          const images = resultImages(b.content);
          for (const a of images) this.mgr.attachments.put(a);
          this.publish('tool.result', {
            id: b.tool_use_id,
            isError: !!b.is_error,
            output: out.slice(0, MAX_TOOL_OUTPUT),
            truncated: out.length > MAX_TOOL_OUTPUT,
            patch,
            attachments: images.length ? images.map(attachmentRef) : undefined,
            parentId: msg.parent_tool_use_id ?? undefined,
          });
        }
        return;
      }
      case 'rate_limit_event': {
        if (this.mgr.quota.onRateLimit(msg.rate_limit_info as any)) {
          void this.interrupt('limit');
        }
        return;
      }
      case 'result': {
        const r: any = msg;
        const errText = r.is_error ? [r.result, ...(r.errors ?? [])].filter(Boolean).join('\n') : '';
        if (errText) this.mgr.quota.onLimitText(errText);
        const end = turnEnd(r, this.stopping, this.mgr.cfg.maxTurns);
        this.stopping = undefined;
        const cost = costSummary(r);
        this.mgr.log(`[claude ${this.id.slice(0, 6)}] ${r.subtype} turns=${r.num_turns} ${cost.line}${errText ? ` error=${JSON.stringify(errText.slice(0, 300))}` : ''}`);
        this.publish('turn.result', {
          subtype: r.subtype,
          isError: !!r.is_error,
          ...end,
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
      body: `${this.place()}${changed.length ? ` · ${changed.length} file${changed.length === 1 ? '' : 's'} changed` : ''}`,
      click: this.link(),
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

export function truncateInput(input: unknown): unknown {
  input = slimAttachments(input);
  const s = JSON.stringify(input ?? {});
  if (s.length <= MAX_TOOL_OUTPUT) return input;
  return { _truncated: true, preview: s.slice(0, MAX_TOOL_OUTPUT) };
}

/** Swaps base64 attachment content (Gmail send/reply/draft) for its decoded size, so the rest of the
 * input (recipients, subject, body) survives truncation and the clients can draw an email card. */
function slimAttachments(input: unknown): unknown {
  if (!input || typeof input !== 'object' || !Array.isArray((input as any).attachments)) return input;
  const atts = (input as any).attachments.map((a: any) => {
    if (!a || typeof a !== 'object' || typeof a.content !== 'string') return a;
    const { content, ...rest } = a;
    return { ...rest, size: Math.floor((content.replace(/=+$/, '').length * 3) / 4) };
  });
  return { ...(input as any), attachments: atts };
}

export class SessionManager {
  private live = new Map<string, Session>();
  /** Images and files sent with prompts, by ref, for previews. Rebuilt from transcripts on a miss. */
  readonly attachments = new AttachmentStore();
  private modelCache?: { at: number; models: ModelInfo[] };
  mcpServer?: (s: Session) => McpSdkServerConfigWithInstance;
  /** The account's claude.ai connectors, passed explicitly because sessions run with strictMcpConfig. */
  readonly connectors = new ConnectorCache(() => discoverConnectors(subscriptionEnv()), (s) => this.log(s));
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
  async transcript(id: string, onAttachment?: (a: AttachmentData) => void, before?: number): Promise<TranscriptItem[]> {
    const items = await this.allItems(id, onAttachment);
    // `before` is a position in the whole conversation; the limit still counts from its end.
    return items.slice(Math.max(0, items.length - MAX_TRANSCRIPT_ITEMS), before === undefined ? undefined : Math.max(0, before));
  }

  /** The newest `count` items; `start` is the position of the first one (0 when nothing is older). */
  async transcriptTail(id: string, count: number): Promise<TranscriptPage> {
    const items = await this.allItems(id);
    const start = Math.max(0, items.length - count);
    return { items: items.slice(start), start };
  }

  private async allItems(id: string, onAttachment?: (a: AttachmentData) => void): Promise<TranscriptItem[]> {
    const row = this.db.prepare('SELECT * FROM sessions WHERE id = ?').get(id) as any;
    const sdkId: string | undefined = id.startsWith('desk:') ? id.slice(5) : (row?.sdk_session_id ?? this.live.get(id)?.sdkSessionId);
    if (!sdkId) return [];
    const msgs = await getSessionMessages(sdkId, { dir: row?.project }).catch(() => []);
    const items = transcriptItems(msgs as any[], onAttachment ?? ((a) => this.attachments.put(a)), row?.project, Infinity);
    // Files Bash commands changed are Rift's own data (`tool.files`), not in Claude Code's transcript.
    const changed = this.db.prepare("SELECT data FROM events WHERE session_id = ? AND type = 'tool.files'").all(id) as Array<{ data: string }>;
    return withBashFiles(items, changed.map((r) => JSON.parse(r.data)));
  }

  /** An image or file sent with a prompt in this session, or an image a tool returned (for previews). */
  async attachment(id: string, ref: string): Promise<AttachmentData> {
    let hit = this.attachments.get(ref);
    if (!hit) {
      // Kept as it goes by: a chat with many screenshots can hold more than the store does.
      await this.transcript(id, (a) => {
        if (a.ref === ref) hit = a;
      });
      if (hit) this.attachments.put(hit);
    }
    if (!hit) throw new RpcError('NOT_FOUND', 'Attachment not found');
    return hit;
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
  /** Names of non-image files sent from the phone. */
  uploads?: string[];
  /** Number of images sent with a user message. */
  images?: number;
  /** Images and phone files sent with a user message, or images a tool returned. Fetched with `session.attachment`. */
  attachments?: AttachmentRef[];
  id?: string;
  name?: string;
  input?: unknown;
  output?: string;
  isError?: boolean;
  /** For file-editing tools: the change, rebuilt from the input (no line numbers). */
  patch?: FilePatch;
  /** Bash: files the command changed, as in its `tool.files` event, and how many more. */
  changed?: FilePatch[];
  more?: number;
}

export interface TranscriptPage {
  items: TranscriptItem[];
  start: number;
}

/** Puts stored `tool.files` events back on their tool calls. */
export function withBashFiles(items: TranscriptItem[], events: Array<{ id?: string; files?: FilePatch[]; more?: number }>): TranscriptItem[] {
  const byId = new Map(events.filter((e) => e.id && e.files?.length).map((e) => [e.id!, e]));
  if (!byId.size) return items;
  for (const it of items) {
    const e = it.kind === 'tool' && it.id ? byId.get(it.id) : undefined;
    if (!e) continue;
    it.changed = e.files;
    if (e.more) it.more = e.more;
  }
  return items;
}

const MAX_TRANSCRIPT_ITEMS = 600;

/** Converts SDK SessionMessages into flat chat items (text, tool calls with their results). */
export function transcriptItems(
  msgs: Array<{ type: string; message: any; parent_tool_use_id: string | null }>,
  onAttachment?: (a: AttachmentData) => void,
  project?: string,
  max = MAX_TRANSCRIPT_ITEMS,
): TranscriptItem[] {
  const items: TranscriptItem[] = [];
  const tools = new Map<string, TranscriptItem>();
  for (const m of msgs) {
    if (m.parent_tool_use_id) continue; // subagent internals
    const content = m.message?.content;
    if (m.type === 'user') {
      const blocks = typeof content === 'string' ? [{ type: 'text', text: content }] : Array.isArray(content) ? content : [];
      const files: string[] = [];
      const uploads: string[] = [];
      const atts: AttachmentRef[] = [];
      let images = 0;
      const flush = (text: string) => {
        items.push({
          kind: 'user',
          text,
          files: files.length ? files.splice(0) : undefined,
          uploads: uploads.length ? uploads.splice(0) : undefined,
          images: images ? images : undefined,
          attachments: atts.length ? atts.splice(0) : undefined,
        });
        images = 0;
      };
      const found = blockAttachments(blocks);
      for (const a of found) onAttachment?.(a);
      const byBlock = new Map<any, AttachmentData[]>();
      for (const a of found) byBlock.set(a.block, [...(byBlock.get(a.block) ?? []), a]);
      for (const b of blocks) {
        atts.push(...(byBlock.get(b) ?? []).map(attachmentRef));
        if (b.type === 'image') {
          images++;
        } else if (b.type === 'document') {
          uploads.push(String(b.title ?? 'document'));
        } else if (b.type === 'text') {
          files.push(...attachedPaths(b.text ?? ''));
          uploads.push(...uploadedNames(b.text ?? ''));
          const t = cleanUserText(b.text ?? '');
          if (t) flush(t);
        } else if (b.type === 'tool_result') {
          const tool = tools.get(b.tool_use_id);
          if (!tool) continue;
          const out = Array.isArray(b.content) ? b.content.filter((c: any) => c.type === 'text').map((c: any) => c.text).join('\n') : String(b.content ?? '');
          tool.output = out.slice(0, MAX_TOOL_OUTPUT);
          tool.isError = !!b.is_error;
          const shown = resultImages(b.content);
          for (const a of shown) onAttachment?.(a);
          if (shown.length) tool.attachments = shown.map(attachmentRef);
        }
      }
      // A message with attachments but no text.
      if (files.length || uploads.length || images || atts.length) flush('');
    } else if (m.type === 'assistant') {
      for (const b of Array.isArray(content) ? content : []) {
        if (b.type === 'text' && b.text?.trim()) items.push({ kind: 'assistant', text: b.text });
        if (b.type === 'tool_use') {
          const it: TranscriptItem = { kind: 'tool', id: b.id, name: b.name, input: truncateInput(b.input), patch: patchFromInput(b.name, b.input, project) };
          tools.set(b.id, it);
          items.push(it);
        }
      }
    }
  }
  return items.slice(-max);
}

/** Drops harness-injected content (system reminders, local command echoes) from user text. */
function cleanUserText(t: string): string {
  const stripped = t
    .replace(/<rift-attachment[^>]*>[\s\S]*?<\/rift-attachment>/g, '')
    .replace(/<rift-upload[^>]*>[\s\S]*?<\/rift-upload>/g, '')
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

/** A file sent from the phone (picked, photographed or pasted), base64-encoded. */
export interface Upload {
  name?: string;
  mediaType: string;
  data: string;
}

const IMAGE_TYPES = ['image/png', 'image/jpeg', 'image/gif', 'image/webp'];
const MAX_IMAGES = 8;
const MAX_UPLOADS = 5;
/** The API's per-image limit applies to the base64 payload. */
const MAX_IMAGE_B64 = 5 * 1024 * 1024;
const MAX_UPLOAD_TEXT = 256 * 1024;

function uploadName(n: unknown, fallback: string): string {
  const name = basename(String(n ?? '')).replace(/[\u0000-\u001f\u007f]/g, '').trim().slice(0, 120);
  return name || fallback;
}

function base64Of(u: Upload, name: string): string {
  const data = String(u.data ?? '').replace(/\s/g, '');
  if (!data || !/^[A-Za-z0-9+/]*={0,2}$/.test(data)) throw new RpcError('BAD_UPLOAD', `Could not read ${name}`);
  return data;
}

/**
 * Prompt blocks for files sent from the phone: images as image blocks, PDFs as document blocks,
 * UTF-8 text inline (stripped back out of the chat by `cleanUserText`). Other binaries are refused.
 */
export function uploadBlocks(images: Upload[], uploads: Upload[]): { blocks: any[]; images: number; names: string[] } {
  const all = [...images, ...uploads];
  const imgs = all.filter((u) => IMAGE_TYPES.includes(String(u.mediaType)));
  const rest = all.filter((u) => !IMAGE_TYPES.includes(String(u.mediaType)));
  if (imgs.length > MAX_IMAGES) throw new RpcError('BAD_UPLOAD', `At most ${MAX_IMAGES} images per message`);
  if (rest.length > MAX_UPLOADS) throw new RpcError('BAD_UPLOAD', `At most ${MAX_UPLOADS} files per message`);
  const blocks: any[] = [];
  for (const [i, u] of imgs.entries()) {
    const name = uploadName(u.name, `image ${i + 1}`);
    const data = base64Of(u, name);
    if (data.length > MAX_IMAGE_B64) throw new RpcError('BAD_UPLOAD', `${name} is too large (images must be under 5 MB)`);
    blocks.push({ type: 'image', source: { type: 'base64', media_type: u.mediaType, data } });
  }
  const names: string[] = [];
  const texts: string[] = [];
  for (const [i, u] of rest.entries()) {
    const name = uploadName(u.name, `file ${i + 1}`);
    const data = base64Of(u, name);
    names.push(name);
    if (String(u.mediaType) === 'application/pdf') {
      blocks.push({ type: 'document', source: { type: 'base64', media_type: 'application/pdf', data }, title: name });
      continue;
    }
    let body: string;
    try {
      body = new TextDecoder('utf-8', { fatal: true }).decode(Buffer.from(data, 'base64'));
    } catch {
      body = '\u0000';
    }
    if (body.includes('\u0000')) throw new RpcError('BAD_UPLOAD', `Can't attach ${name}: only images, PDFs and text files are supported`);
    if (body.length > MAX_UPLOAD_TEXT) body = body.slice(0, MAX_UPLOAD_TEXT) + '\n… (truncated)';
    texts.push(uploadText(name, body));
  }
  if (texts.length) blocks.push({ type: 'text', text: texts.join('\n\n') });
  return { blocks, images: imgs.length, names };
}

function xmlAttr(v: string): string {
  return v.replace(/[&"<>]/g, (c) => `&#${c.charCodeAt(0)};`);
}

function unXmlAttr(v: string): string {
  return v.replace(/&#(\d+);/g, (_, n) => String.fromCharCode(Number(n)));
}

function uploadText(name: string, body: string): string {
  return `<rift-upload name="${xmlAttr(name)}">\nThe user attached ${name} from their phone:\n${body}\n</rift-upload>`;
}

/** An image or file sent with a prompt, as listed on user messages (data comes from `session.attachment`). */
export interface AttachmentRef {
  ref: string;
  kind: 'image' | 'pdf' | 'text';
  name: string;
  mediaType: string;
  /** Decoded size in bytes. */
  size: number;
}

export interface AttachmentData extends AttachmentRef {
  /** Base64. */
  data: string;
  /** The content block it came from (not serialized). */
  block?: unknown;
}

export function attachmentRef(a: AttachmentData): AttachmentRef {
  return { ref: a.ref, kind: a.kind, name: a.name, mediaType: a.mediaType, size: a.size };
}

function b64Size(b64: string): number {
  return Math.floor((b64.length * 3) / 4) - (b64.endsWith('==') ? 2 : b64.endsWith('=') ? 1 : 0);
}

function refOf(mediaType: string, data: string): string {
  return createHash('sha256').update(mediaType).update('\0').update(data).digest('hex').slice(0, 24);
}

/**
 * Images, PDFs and phone text files inside a user message's content blocks. Used for live messages
 * and transcripts alike, so refs match. Covers images pasted in the terminal or VS Code too.
 */
export function blockAttachments(blocks: any[]): AttachmentData[] {
  const out: AttachmentData[] = [];
  let images = 0;
  for (const b of blocks) {
    const src = b?.source;
    if (b?.type === 'image' && src?.type === 'base64' && typeof src.data === 'string') {
      const mediaType = String(src.media_type ?? 'image/png');
      out.push({ ref: refOf(mediaType, src.data), kind: 'image', name: `Image ${++images}`, mediaType, size: b64Size(src.data), data: src.data, block: b });
    } else if (b?.type === 'document' && src?.type === 'base64' && typeof src.data === 'string') {
      const mediaType = String(src.media_type ?? 'application/pdf');
      out.push({ ref: refOf(mediaType, src.data), kind: 'pdf', name: String(b.title ?? 'document.pdf'), mediaType, size: b64Size(src.data), data: src.data, block: b });
    } else if (b?.type === 'text' && typeof b.text === 'string') {
      for (const m of b.text.matchAll(/<rift-upload name="([^"]*)">\n[^\n]*\n([\s\S]*?)\n<\/rift-upload>/g)) {
        const data = Buffer.from(m[2], 'utf8').toString('base64');
        out.push({ ref: refOf('text/plain', data), kind: 'text', name: unXmlAttr(m[1]), mediaType: 'text/plain', size: Buffer.byteLength(m[2]), data, block: b });
      }
    }
  }
  return out;
}

/** Images a tool returned (a screenshot, an image file Claude read), from its result's content. */
export function resultImages(content: unknown): AttachmentData[] {
  return Array.isArray(content) ? blockAttachments(content.filter((b: any) => b?.type === 'image')) : [];
}

/** Bounded by total size; least recently used entries go first. */
export class AttachmentStore {
  private map = new Map<string, AttachmentData>();
  private bytes = 0;
  constructor(private readonly maxBytes = 96 * 1024 * 1024) {}

  put(a: AttachmentData): void {
    const { block: _, ...entry } = a;
    this.delete(a.ref);
    this.map.set(a.ref, entry);
    this.bytes += entry.data.length;
    for (const k of this.map.keys()) {
      if (this.bytes <= this.maxBytes || k === a.ref) break;
      this.delete(k);
    }
  }

  get(ref: string): AttachmentData | undefined {
    const v = this.map.get(ref);
    if (v) {
      this.map.delete(ref);
      this.map.set(ref, v);
    }
    return v;
  }

  private delete(ref: string): void {
    const v = this.map.get(ref);
    if (!v) return;
    this.bytes -= v.data.length;
    this.map.delete(ref);
  }
}

function uploadedNames(t: string): string[] {
  return [...t.matchAll(/<rift-upload name="([^"]*)">/g)].map((m) => unXmlAttr(m[1]));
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
