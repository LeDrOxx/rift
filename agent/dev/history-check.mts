// Manual check: unified per-folder history + transcript conversion against real sessions.
import { getSessionMessages, listSessions } from '@anthropic-ai/claude-agent-sdk';
import { transcriptItems } from '../src/sessions.js';
const dir = process.argv[2];
const infos = await listSessions({ dir, limit: 5 });
for (const id of process.argv.slice(3)) {
  const items = transcriptItems((await getSessionMessages(id, { dir })) as any[]);
  const counts = items.reduce((m: any, i) => ((m[i.kind] = (m[i.kind] ?? 0) + 1), m), {});
  console.log(id.slice(0, 8), infos.find((i) => i.sessionId === id)?.summary, counts);
  for (const i of items.slice(0, 4)) console.log('   ', i.kind, (i.text ?? i.name ?? '').replace(/\s+/g, ' ').slice(0, 70), i.output !== undefined ? `→ ${i.output.length} chars out` : '');
}
