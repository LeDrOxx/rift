import { basename } from 'node:path';
import { IS_MAC, run, TOOLS } from '../proc.js';

/**
 * PIDs of idb_companion processes left behind by a Rift agent that died: parent PID 1 (their agent
 * is gone) and one of our `rift-idb-` sockets. Companions of a running agent, or started by
 * anything else, never match. `ps` is the output of `ps -axww -o pid=,ppid=,command=`.
 */
export function orphanCompanions(ps: string): number[] {
  const pids: number[] = [];
  for (const line of ps.split('\n')) {
    const m = /^\s*(\d+)\s+1\s+(.+?) --udid \S+ --grpc-domain-sock (\S+)\s*$/.exec(line);
    if (!m) continue;
    const [, pid, exe, sock] = m;
    const ours = exe === TOOLS.idbCompanion || /^(\S*\/)?idb_companion$/.test(exe);
    if (ours && /^rift-idb-[^/]+\.sock$/.test(basename(sock))) pids.push(Number(pid));
  }
  return pids;
}

const listPs = async () => (await run('/bin/ps', ['-axww', '-o', 'pid=,ppid=,command='])).stdout;

const signal = (pid: number, sig: NodeJS.Signals) => {
  try {
    process.kill(pid, sig);
  } catch {
    /* already gone */
  }
};

/**
 * Agent startup: stops orphaned companions, with SIGKILL for those that ignore SIGTERM. Lists them
 * again before the SIGKILL so a reused PID is never hit. Returns how many it found.
 */
export async function stopOrphanCompanions(list: () => Promise<string> = listPs, graceMs = 2000): Promise<number> {
  if (!IS_MAC) return 0;
  const found = orphanCompanions(await list());
  if (!found.length) return 0;
  for (const pid of found) signal(pid, 'SIGTERM');
  await new Promise((r) => setTimeout(r, graceMs));
  const left = new Set(orphanCompanions(await list()));
  for (const pid of found) if (left.has(pid)) signal(pid, 'SIGKILL');
  return found.length;
}
