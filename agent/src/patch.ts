import { isAbsolute, relative } from 'node:path';

/**
 * What a file-editing tool call changed, for the chat's inline diffs. Lines keep their unified-diff
 * prefix (` `, `-`, `+`). `oldStart`/`newStart` of 0 means the line numbers aren't known (a diff
 * rebuilt from the tool input rather than taken from Claude Code's result).
 */
export interface FilePatch {
  path: string;
  added: number;
  removed: number;
  hunks: Array<{ oldStart: number; newStart: number; lines: string[] }>;
  created?: boolean;
  deleted?: boolean;
  truncated?: boolean;
}

const MAX_LINES = 300;
const MAX_LINE_CHARS = 400;
/** Beyond this many old×new lines the LCS table gets too big; show all-removed then all-added. */
const MAX_LCS_CELLS = 250_000;

export const EDIT_TOOLS = new Set(['Edit', 'MultiEdit', 'Write', 'NotebookEdit']);

function relPath(p: string, project?: string): string {
  if (!project || !isAbsolute(p)) return p;
  const r = relative(project, p);
  return r && !r.startsWith('..') && !isAbsolute(r) ? r : p;
}

function splitLines(s: string): string[] {
  if (s === '') return [];
  const lines = s.split('\n');
  if (lines.length > 1 && lines[lines.length - 1] === '') lines.pop();
  return lines;
}

/** Line-level diff (LCS), as prefixed lines. */
export function diffLines(a: string[], b: string[]): string[] {
  // Trim the common head and tail first; edits are usually small.
  let head = 0;
  while (head < a.length && head < b.length && a[head] === b[head]) head++;
  let tail = 0;
  while (tail < a.length - head && tail < b.length - head && a[a.length - 1 - tail] === b[b.length - 1 - tail]) tail++;
  const out: string[] = a.slice(0, head).map((l) => ` ${l}`);
  const x = a.slice(head, a.length - tail);
  const y = b.slice(head, b.length - tail);
  if (x.length * y.length > MAX_LCS_CELLS) {
    out.push(...x.map((l) => `-${l}`), ...y.map((l) => `+${l}`));
  } else {
    const n = x.length;
    const m = y.length;
    const t: Uint32Array[] = Array.from({ length: n + 1 }, () => new Uint32Array(m + 1));
    for (let i = n - 1; i >= 0; i--) {
      for (let j = m - 1; j >= 0; j--) t[i][j] = x[i] === y[j] ? t[i + 1][j + 1] + 1 : Math.max(t[i + 1][j], t[i][j + 1]);
    }
    let i = 0;
    let j = 0;
    while (i < n && j < m) {
      if (x[i] === y[j]) {
        out.push(` ${x[i++]}`);
        j++;
      } else if (t[i + 1][j] >= t[i][j + 1]) out.push(`-${x[i++]}`);
      else out.push(`+${y[j++]}`);
    }
    while (i < n) out.push(`-${x[i++]}`);
    while (j < m) out.push(`+${y[j++]}`);
  }
  out.push(...a.slice(a.length - tail).map((l) => ` ${l}`));
  return out;
}

/** Counts lines and applies the size caps. */
function finish(path: string, hunks: FilePatch['hunks'], extra: Partial<FilePatch> = {}): FilePatch {
  let added = 0;
  let removed = 0;
  for (const h of hunks) {
    for (const l of h.lines) {
      if (l.startsWith('+')) added++;
      else if (l.startsWith('-')) removed++;
    }
  }
  let budget = MAX_LINES;
  let truncated = false;
  const capped: FilePatch['hunks'] = [];
  for (const h of hunks) {
    if (budget <= 0) {
      truncated = true;
      break;
    }
    const lines = h.lines.slice(0, budget).map((l) => {
      if (l.length <= MAX_LINE_CHARS) return l;
      truncated = true;
      return `${l.slice(0, MAX_LINE_CHARS)}…`;
    });
    if (lines.length < h.lines.length) truncated = true;
    budget -= lines.length;
    capped.push({ oldStart: h.oldStart, newStart: h.newStart, lines });
  }
  return { path, added, removed, hunks: capped, ...extra, ...(truncated ? { truncated: true } : {}) };
}

/** Keeps only changed lines plus a little context around them, so a big edit's preview isn't mostly unchanged code. */
function trimContext(lines: string[], context = 3): string[][] {
  const changed = lines.map((l) => !l.startsWith(' '));
  if (!changed.some(Boolean)) return [];
  const keep = changed.map((_, i) => {
    for (let k = Math.max(0, i - context); k <= Math.min(lines.length - 1, i + context); k++) if (changed[k]) return true;
    return false;
  });
  const groups: string[][] = [];
  let cur: string[] | undefined;
  lines.forEach((l, i) => {
    if (keep[i]) (cur ??= []).push(l);
    else if (cur) {
      groups.push(cur);
      cur = undefined;
    }
  });
  if (cur) groups.push(cur);
  return groups;
}

/** A patch rebuilt from a tool's input (no line numbers). Used before the result arrives and for history. */
export function patchFromInput(name: string, input: unknown, project?: string): FilePatch | undefined {
  if (!EDIT_TOOLS.has(name) || !input || typeof input !== 'object') return undefined;
  const i = input as Record<string, any>;
  if (i._truncated) return undefined;
  const path = typeof i.file_path === 'string' ? relPath(i.file_path, project) : typeof i.notebook_path === 'string' ? relPath(i.notebook_path, project) : '';
  if (!path) return undefined;
  const edit = (o: unknown, n: unknown) => trimContext(diffLines(splitLines(String(o ?? '')), splitLines(String(n ?? '')))).map((lines) => ({ oldStart: 0, newStart: 0, lines }));
  switch (name) {
    case 'Edit':
      return typeof i.new_string === 'string' ? finish(path, edit(i.old_string, i.new_string)) : undefined;
    case 'MultiEdit':
      return Array.isArray(i.edits) ? finish(path, i.edits.flatMap((e: any) => edit(e?.old_string, e?.new_string))) : undefined;
    case 'Write':
      return typeof i.content === 'string' ? finish(path, [{ oldStart: 0, newStart: 1, lines: splitLines(i.content).map((l) => `+${l}`) }]) : undefined;
    case 'NotebookEdit':
      return typeof i.new_source === 'string' ? finish(path, [{ oldStart: 0, newStart: 0, lines: splitLines(i.new_source).map((l) => `+${l}`) }]) : undefined;
  }
  return undefined;
}

/** The real patch from Claude Code's structured tool result (Edit/MultiEdit/Write), with line numbers. */
export function patchFromResult(result: unknown, project?: string): FilePatch | undefined {
  if (!result || typeof result !== 'object') return undefined;
  const r = result as Record<string, any>;
  if (typeof r.filePath !== 'string' || !Array.isArray(r.structuredPatch)) return undefined;
  const path = relPath(r.filePath, project);
  if (r.type === 'create' && typeof r.content === 'string' && r.structuredPatch.length === 0) {
    return finish(path, [{ oldStart: 0, newStart: 1, lines: splitLines(r.content).map((l) => `+${l}`) }], { created: true });
  }
  if (r.structuredPatch.length === 0) return undefined;
  const hunks = r.structuredPatch
    .filter((h: any) => h && Array.isArray(h.lines))
    .map((h: any) => ({ oldStart: Number(h.oldStart) || 0, newStart: Number(h.newStart) || 0, lines: h.lines.map(String).filter((l: string) => !l.startsWith('\\')) }));
  return finish(path, hunks, r.type === 'create' ? { created: true } : {});
}

/** A file's unified diff (`git diff` output) as a FilePatch with line numbers. */
export function patchFromUnified(path: string, diff: string): FilePatch {
  const hunks: FilePatch['hunks'] = [];
  let cur: FilePatch['hunks'][number] | undefined;
  for (const line of diff.split('\n')) {
    const h = /^@@ -(\d+)(?:,\d+)? \+(\d+)/.exec(line);
    if (h) {
      cur = { oldStart: Number(h[1]), newStart: Number(h[2]), lines: [] };
      hunks.push(cur);
    } else if (cur && (line.startsWith('+') || line.startsWith('-') || line.startsWith(' '))) {
      cur.lines.push(line);
    }
  }
  return finish(path, hunks);
}

const READ_ONLY_COMMANDS = new Set([
  'cat', 'head', 'tail', 'less', 'grep', 'egrep', 'rg', 'ag', 'ls', 'tree', 'wc', 'pwd', 'echo', 'printf', 'which', 'type', 'file', 'stat', 'du', 'df',
  'cd', 'diff', 'cmp', 'sort', 'uniq', 'cut', 'tr', 'column', 'jq', 'awk', 'basename', 'dirname', 'realpath', 'date', 'env', 'true', 'false', 'test', '[',
  'ps', 'uname', 'whoami', 'id', 'sleep', 'nl', 'od', 'xxd', 'hexdump', 'strings', 'md5', 'shasum', 'sha256sum', 'curl', 'ping', 'lsof', 'xcrun',
]);
const READ_ONLY_GIT = new Set(['status', 'diff', 'log', 'show', 'grep', 'blame', 'ls-files', 'rev-parse', 'branch', 'remote', 'describe', 'shortlog', 'cat-file', 'config', 'tag', 'reflog']);

/**
 * True unless a Bash command is clearly read-only (cat, grep, sed -n, git diff…). Rift snapshots
 * the working tree around the rest to show which files they changed.
 */
export function bashMayWrite(command: string): boolean {
  // Output redirection to a file (not /dev/null, not fd duplication).
  if (/(^|[^0-9&<>])>>?\s*(?!&|\/dev\/null)[^\s|&;]/.test(command.replace(/'[^']*'|"[^"]*"/g, '""'))) return true;
  for (const seg of command.split(/&&|\|\||[;|\n]/)) {
    const words = seg.trim().replace(/^(\w+=\S*\s+)+/, '').split(/\s+/).filter(Boolean);
    if (!words.length) continue;
    const [cmd, sub] = words;
    if (cmd === 'git') {
      const verb = words.slice(1).find((w) => !w.startsWith('-') && words[words.indexOf(w) - 1] !== '-C');
      if (verb && READ_ONLY_GIT.has(verb)) continue;
      return true;
    }
    if (cmd === 'sed') {
      if (words.some((w) => /^-[a-zA-Z]*i/.test(w) || w === '--in-place')) return true;
      continue;
    }
    if (cmd === 'find') {
      if (words.some((w) => w === '-delete' || w === '-exec' || w === '-execdir')) return true;
      continue;
    }
    if (cmd === 'xargs' && sub && READ_ONLY_COMMANDS.has(sub)) continue;
    if (!READ_ONLY_COMMANDS.has(cmd)) return true;
  }
  return false;
}
