// Runs one read-only task through the SDK under different option sets and prints what each
// run loaded and what its result message reports (cost, per-model tokens, turns).
//   npx tsx dev/usage-compare.mts [project-dir] [variant...]
// Variants: rift (Rift's session options before guardrails), guarded (Rift's current options).
import { query, type Options } from '@anthropic-ai/claude-agent-sdk';
import { subscriptionEnv, sessionGuardrails } from '../src/sessions.js';
import { loadConfig } from '../src/config.js';

const cwd = process.argv[2] ?? process.cwd();
const wanted = process.argv.slice(3);
const PROMPT = process.env.PROMPT ?? 'Read agent/src/quota.ts and summarise what it does in exactly 3 short bullets. Do not edit anything.';
const READ_ONLY = new Set(['Read', 'Grep', 'Glob']);
const cfg = loadConfig();

const base: Options = {
  cwd,
  env: subscriptionEnv(),
  settingSources: ['user', 'project', 'local'],
  systemPrompt: { type: 'preset', preset: 'claude_code' },
  includePartialMessages: true,
  permissionMode: 'default',
  // Safety net for the experiment: never let a variant change anything.
  canUseTool: async (name, input) =>
    READ_ONLY.has(name) ? { behavior: 'allow', updatedInput: input } : { behavior: 'deny', message: 'read-only experiment' },
};

const variants: Record<string, Options> = {
  rift: { ...base, model: 'opus', effort: cfg.effort },
  guarded: { ...base, ...sessionGuardrails(cfg) },
};

for (const [name, options] of Object.entries(variants)) {
  if (wanted.length && !wanted.includes(name)) continue;
  const t0 = Date.now();
  for await (const msg of query({ prompt: PROMPT, options })) {
    const m: any = msg;
    if (m.type === 'system' && m.subtype === 'init') {
      if (m.apiKeySource && m.apiKeySource !== 'none') throw new Error(`not a subscription session: ${m.apiKeySource}`);
      console.log(`\n=== ${name} ===`);
      console.log(`model=${m.model} tools=${m.tools.length} mcp=${m.mcp_servers.map((s: any) => `${s.name}:${s.status}`).join(',') || '-'}`);
      console.log(`plugins=${(m.plugins ?? []).map((p: any) => p.name).join(',') || '-'} skills=${m.skills?.length ?? '?'} agents=${m.agents?.length ?? '?'}`);
    } else if (m.type === 'result') {
      if (process.env.SHOW) console.log(`reply: ${String(m.result ?? "").slice(0, 200)}`);
      console.log(`result=${m.subtype} turns=${m.num_turns} cost=$${m.total_cost_usd.toFixed(4)} wall=${((Date.now() - t0) / 1000).toFixed(1)}s`);
      for (const [model, u] of Object.entries<any>(m.modelUsage)) {
        console.log(`  ${model}: in=${u.inputTokens} out=${u.outputTokens} cacheRead=${u.cacheReadInputTokens} cacheWrite=${u.cacheCreationInputTokens} $${u.costUSD.toFixed(4)}`);
      }
    }
  }
}
