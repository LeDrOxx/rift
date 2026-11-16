import { query, type McpServerConfig, type SDKUserMessage } from '@anthropic-ai/claude-agent-sdk';
import { tmpdir } from 'node:os';
import { claudeExecOption } from './claudeBin.js';

/**
 * claude.ai connectors (ClickUp, Gmail, …) for Rift sessions.
 *
 * Sessions run with `strictMcpConfig`, which drops every MCP server Rift doesn't pass itself,
 * connectors included. So Rift asks a throwaway Claude Code process for the account's connectors
 * and passes them explicitly. The probe sends no prompt (no usage) and loads no setting sources,
 * so plugin and project MCP servers never start. Connector tools are deferred behind ToolSearch:
 * Claude sees their names and loads one only when it needs it.
 */

export type Connectors = Record<string, McpServerConfig>;

const DISCOVER_TIMEOUT_MS = 10_000;
const REFRESH_MS = 10 * 60_000;

const idle: AsyncIterable<SDKUserMessage> = {
  [Symbol.asyncIterator]: () => ({ next: () => new Promise<IteratorResult<SDKUserMessage>>(() => {}) }),
};

/** Lists the account's claude.ai connectors. Empty when there are none or the account can't be reached. */
export async function discoverConnectors(env: Record<string, string>): Promise<Connectors> {
  const q = query({
    prompt: idle,
    options: { ...claudeExecOption(), cwd: tmpdir(), env, settingSources: [], tools: [], strictMcpConfig: false },
  });
  try {
    await q.initializationResult();
    // The connector list arrives from claude.ai shortly after start-up, all at once.
    const deadline = Date.now() + DISCOVER_TIMEOUT_MS;
    while (Date.now() < deadline) {
      const found = (await q.mcpServerStatus()).filter((s) => s.scope === 'claudeai' && s.config?.type === 'claudeai-proxy');
      if (found.length) return Object.fromEntries(found.filter((s) => s.status !== 'disabled').map((s) => [s.name, s.config as McpServerConfig]));
      await new Promise((r) => setTimeout(r, 250));
    }
    return {};
  } finally {
    q.close();
  }
}

/** Cached connector list, refreshed in the background so session start never waits on it. */
export class ConnectorCache {
  private value?: Connectors;
  private at = 0;
  private inflight?: Promise<Connectors>;

  constructor(
    private discover: () => Promise<Connectors>,
    private log: (s: string) => void = () => {},
  ) {}

  /** Last known connectors, or undefined before the first discovery finishes. Kicks off a refresh when stale. */
  current(): Connectors | undefined {
    if (Date.now() - this.at > REFRESH_MS) void this.refresh();
    return this.value;
  }

  refresh(): Promise<Connectors> {
    this.inflight ??= this.discover()
      .then((c) => {
        this.value = c;
        this.at = Date.now();
        this.log(`[connectors] ${Object.keys(c).length} found`);
        return c;
      })
      .catch((e) => {
        this.log(`[connectors] discovery failed: ${e?.message ?? e}`);
        this.at = Date.now(); // don't retry on every session start
        return this.value ?? {};
      })
      .finally(() => {
        this.inflight = undefined;
      });
    return this.inflight;
  }
}
