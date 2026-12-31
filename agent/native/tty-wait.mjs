// Whether what runs in a terminal is waiting for someone to type (macOS). Nothing reports that, but
// `sample` shows which system call a process sits in.
import { execFile } from 'node:child_process';

const run = (file, args) =>
  new Promise((resolve) => execFile(file, args, { timeout: 5000, maxBuffer: 8 * 1024 * 1024 }, (_err, out) => resolve(String(out ?? ''))));

/** `ps` rows of the foreground job that have no child in it: a shell waiting for its command isn't asked. */
export function foregroundLeaves(ps) {
  const rows = ps.split('\n').map((l) => l.trim().split(/\s+/).map(Number)).filter((r) => r.length === 4 && r.every(Number.isFinite));
  const job = rows.filter(([, , pgid, tpgid]) => pgid === tpgid);
  return job.filter(([pid]) => !job.some(([, ppid]) => ppid === pid)).map(([pid]) => pid);
}

/**
 * What the main thread was doing in every sample: 'read'; 'events' for programs that wait for several
 * things at once (menus, Node), where the keyboard may be one of them; 'other'; or undefined when
 * macOS doesn't let us look (another user's process, such as sudo).
 */
export function mainThreadCall(text) {
  const graph = text.slice(text.indexOf('Call graph:') + 1).split('\n').slice(1);
  if (!text.includes('Call graph:')) return undefined;
  const start = graph.findIndex((l) => /^\s*\d+ Thread_/.test(l));
  if (start < 0) return undefined;
  const total = /\d+/.exec(graph[start])[0];
  for (const l of graph.slice(start + 1)) {
    if (/^\s*\d+ Thread_/.test(l) || !l.trim()) break;
    const m = /^[\s+!:|]*(\d+)\s+(\S+)\s+\(in libsystem_kernel\.dylib\)/.exec(l);
    if (!m || m[1] !== total) continue;
    if (/^_*(read|readv)(_nocancel)?$/.test(m[2])) return 'read';
    if (/^_*(select|pselect|poll|kevent|kevent64|kevent_qos)(_nocancel|\$.*)?$/.test(m[2])) return 'events';
  }
  return 'other';
}

/** true: it waits for typing. false: it doesn't. null: can't tell. */
export async function waitsForTyping(tty) {
  const leaves = foregroundLeaves(await run('/bin/ps', ['-t', tty.replace('/dev/', ''), '-o', 'pid=,ppid=,pgid=,tpgid=']));
  // A long pipeline: the first ones are where the keyboard is.
  const answers = await Promise.all(leaves.slice(0, 4).map(async (pid) => {
    const call = mainThreadCall(await run('/usr/bin/sample', [String(pid), '0.1', '20', '-mayDie', '-file', '/dev/stdout']));
    if (call === 'other') return false;
    if (call !== 'read') return null;
    // Reading, but from the keyboard?
    const fds = await run('/usr/sbin/lsof', ['-w', '-nP', '-a', '-p', String(pid), '-d', '0,3-9', '-Fn']);
    const on = [...fds.matchAll(/^f(\d+)\nn(.*)$/gm)].filter(([, , name]) => name === tty || name === '/dev/tty').map(([, fd]) => fd);
    return on.includes('0') ? true : on.length ? null : false;
  }));
  if (answers.includes(true)) return true;
  return !answers.length || answers.includes(null) ? null : false;
}
