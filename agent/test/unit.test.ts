import { describe, expect, it, beforeEach } from 'vitest';
import { mkdtempSync, mkdirSync, writeFileSync, symlinkSync, realpathSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { execFileSync } from 'node:child_process';
import { openDb, kvSet } from '../src/db.js';
import { Auth } from '../src/auth.js';
import { EventBus } from '../src/events.js';
import { Projects } from '../src/projects.js';
import * as git from '../src/git.js';
import { QuotaGuard, parseResetFromText, looksLikeLimit, toPercent } from '../src/quota.js';
import { NullNotifier } from '../src/notify.js';
import { ConnectorCache } from '../src/connectors.js';
import { bashMayWrite, patchFromInput, patchFromResult, patchFromUnified } from '../src/patch.js';
import { costSummary, pinnedModelList, sessionGuardrails, subscriptionEnv, transcriptItems, truncateInput, withBashFiles, uploadBlocks, blockAttachments, resultImages, AttachmentStore } from '../src/sessions.js';
import { reconcileUsage, type UsageSnapshot } from '../src/usage.js';
import { AnnexBSplitter, nalTypes } from '../src/stream/h264.js';
import { KEYCODES } from '../src/stream/scrcpySource.js';
import { pickerDevices, type Device } from '../src/devices.js';
import { NAMED_KEYS } from '../src/stream/idbSource.js';
import { launchArgs, readLaunchConfigs, stripJsonc } from '../src/launchConfigs.js';
import { isKeyframeRequest } from '../src/stream/webrtc.js';
import { DEFAULT_MODEL, DEFAULT_TOOLS, defaults, learnModelAliases, pinModel, type RiftConfig } from '../src/config.js';

const tmp = () => realpathSync(mkdtempSync(join(tmpdir(), 'rift-test-')));
const sh = (cwd: string, ...args: string[]) => execFileSync('git', ['-C', cwd, ...args], { encoding: 'utf8' });

function cfgFor(root: string): RiftConfig {
  return { port: 0, allowedRoots: [root], ntfyTopic: 't', ntfyServer: 'http://x', notifications: true, permissionMode: 'default', autoHotReload: true };
}

describe('auth', () => {
  let auth: Auth;
  beforeEach(() => (auth = new Auth(openDb(':memory:'))));

  it('pairs once with a fresh code and verifies the token', () => {
    const code = auth.newPairCode();
    const r = auth.claim(code, 'iPhone')!;
    expect(r.token).toHaveLength(43);
    expect(auth.verify(r.token)?.id).toBe(r.deviceId);
    expect(auth.claim(code, 'again')).toBeNull(); // single use
  });

  it('rejects expired codes, bad and revoked tokens', () => {
    const code = auth.newPairCode(Date.now() - 6 * 60_000);
    expect(auth.claim(code, 'x')).toBeNull();
    expect(auth.verify('nope')).toBeNull();
    const r = auth.claim(auth.newPairCode(), 'iPhone')!;
    auth.revoke(r.deviceId.slice(0, 8));
    expect(auth.verify(r.token)).toBeNull();
  });
});

describe('path allow-list', () => {
  it('allows folders inside roots and blocks symlink escapes', () => {
    const root = tmp();
    const outside = tmp();
    mkdirSync(join(root, 'app'));
    symlinkSync(outside, join(root, 'sneaky'));
    const p = new Projects(openDb(':memory:'), cfgFor(root));
    expect(p.assertAllowed(join(root, 'app'))).toBe(join(root, 'app'));
    expect(() => p.assertAllowed(join(root, 'sneaky'))).toThrow(/Outside allowed/);
    expect(() => p.assertAllowed(outside)).toThrow(/Outside allowed/);
    expect(() => p.assertAllowed(join(root, 'app', '..', '..'))).toThrow();
  });
});

describe('git history graph', () => {
  const c = (sha: string, ...parents: string[]) => ({ sha, parents });

  it('keeps a linear history in one lane', () => {
    const rows = git.layoutGraph([c('c', 'b'), c('b', 'a'), c('a')]);
    expect(rows.map((r) => r.col)).toEqual([0, 0, 0]);
    expect(rows[1]).toEqual({ col: 0, ins: [0], pass: [], outs: [0] });
    expect(rows[2].outs).toEqual([]); // root commit ends the lane
  });

  it('opens a second lane for a merge and joins it again at the fork point', () => {
    // M merges A and B, both branched from R
    const rows = git.layoutGraph([c('m', 'a', 'b'), c('a', 'r'), c('b', 'r'), c('r')]);
    expect(rows[0]).toEqual({ col: 0, ins: [], pass: [], outs: [0, 1] });
    expect(rows[1]).toEqual({ col: 0, ins: [0], pass: [1], outs: [0] });
    expect(rows[2]).toEqual({ col: 1, ins: [1], pass: [0], outs: [0] }); // B's line bends back into lane 0
    expect(rows[3]).toEqual({ col: 0, ins: [0], pass: [], outs: [] });
  });

  it('puts a branch tip that nothing descends from in a free lane', () => {
    const rows = git.layoutGraph([c('x', 'r'), c('y', 'r'), c('r')]);
    expect(rows[0].col).toBe(0);
    expect(rows[1]).toEqual({ col: 1, ins: [], pass: [0], outs: [0] });
  });

  it('parses refs and drops origin/HEAD', () => {
    const sha = 'a'.repeat(40);
    const out = `\x1e${sha}\x1f${'b'.repeat(40)} ${'c'.repeat(40)}\x1ft\x1f1700000000\x1fMerge \x1fHEAD -> main, tag: v1, origin/main, origin/HEAD, feature/x\n`;
    const [r] = git.parseLog(out, new Set(['origin']));
    expect(r.parents).toHaveLength(2);
    expect(r.ts).toBe(1_700_000_000_000);
    expect(r.refs).toEqual([
      { name: 'main', kind: 'branch', current: true },
      { name: 'v1', kind: 'tag' },
      { name: 'origin/main', kind: 'remote' },
      { name: 'feature/x', kind: 'branch' }, // slash in a branch name is not a remote
    ]);
  });

  it('logs a real repo, shows a commit and refuses ids that are not hashes', async () => {
    const d = tmp();
    sh(d, 'init', '-q', '-b', 'main');
    sh(d, 'config', 'user.email', 't@t');
    sh(d, 'config', 'user.name', 't');
    expect((await git.log(d)).commits).toEqual([]); // no commits yet
    writeFileSync(join(d, 'a.txt'), 'one\n');
    sh(d, 'add', '-A');
    sh(d, 'commit', '-q', '-m', 'first');
    sh(d, 'checkout', '-q', '-b', 'topic');
    writeFileSync(join(d, 'b.txt'), 'two\n');
    sh(d, 'add', '-A');
    sh(d, 'commit', '-q', '-m', 'on topic');
    sh(d, 'checkout', '-q', 'main');
    writeFileSync(join(d, 'c.txt'), 'three\n');
    sh(d, 'add', '-A');
    sh(d, 'commit', '-q', '-m', 'on main');
    sh(d, 'merge', '-q', '--no-edit', 'topic');
    sh(d, 'tag', 'v1');
    writeFileSync(join(d, 'stash.txt'), 'x\n');
    sh(d, 'add', '-A');
    sh(d, 'stash', '-q');

    const { commits, hasMore } = await git.log(d);
    expect(hasMore).toBe(false);
    expect(commits.map((x) => x.subject)).toHaveLength(4); // the stash is not a dot
    expect(commits[0].parents).toHaveLength(2);
    expect(commits[0].refs.map((r) => r.name)).toEqual(expect.arrayContaining(['main', 'v1']));
    expect(commits[0].graph.outs).toHaveLength(2);
    expect((await git.log(d, 2)).hasMore).toBe(true);

    const root = commits.find((x) => x.subject === 'first')!;
    const first = await git.commitFiles(d, root.sha);
    expect(first.files.map((f) => [f.path, f.status])).toEqual([['a.txt', 'A']]);
    const merge = await git.commitFiles(d, commits[0].sha);
    expect(merge.files.map((f) => f.path)).toEqual(['b.txt']); // against the first parent
    const diff = await git.fileDiff(d, 'a.txt', first.from, first.to);
    expect(diff.diff).toContain('+one');

    await expect(git.commitFiles(d, '--output=/tmp/x')).rejects.toThrow('Bad commit');
    await expect(git.changesBetween(d, 'HEAD', '--help')).rejects.toThrow('Bad commit');
    await expect(git.fileDiff(d, 'a.txt', '-p', first.to)).rejects.toThrow('Bad commit');
  });
});

describe('git', () => {
  function repo(): string {
    const d = tmp();
    sh(d, 'init', '-q', '-b', 'main');
    sh(d, 'config', 'user.email', 't@t');
    sh(d, 'config', 'user.name', 't');
    writeFileSync(join(d, 'a.txt'), 'one\ntwo\n');
    writeFileSync(join(d, '.gitignore'), 'build/\n');
    sh(d, 'add', '-A');
    sh(d, 'commit', '-q', '-m', 'init');
    return d;
  }

  it('reports modified and untracked files, ignoring gitignored ones', async () => {
    const d = repo();
    writeFileSync(join(d, 'a.txt'), 'one\nTWO\nthree\n');
    writeFileSync(join(d, 'new.dart'), 'void main() {}\n');
    mkdirSync(join(d, 'build'));
    writeFileSync(join(d, 'build', 'out.bin'), 'x');
    const files = await git.status(d);
    expect(files).toEqual([
      { path: 'a.txt', status: 'M', oldPath: undefined, added: 2, removed: 1 },
      { path: 'new.dart', status: '?', added: 1, removed: 0 },
    ]);
  });

  it('snapshots include untracked files without touching the real index', async () => {
    const d = repo();
    const before = await git.snapshot(d);
    writeFileSync(join(d, 'added.txt'), 'hi\n');
    writeFileSync(join(d, 'a.txt'), 'changed\n');
    const after = await git.snapshot(d);
    const changed = await git.changesBetween(d, before, after);
    expect(changed.map((f) => `${f.status}:${f.path}`).sort()).toEqual(['A:added.txt', 'M:a.txt']);
    expect(sh(d, 'diff', '--cached', '--name-only').trim()).toBe(''); // index untouched
  });

  it('discard is undoable from a snapshot', async () => {
    const d = repo();
    writeFileSync(join(d, 'a.txt'), 'edited\n');
    const undo = await git.snapshot(d);
    await git.discard(d, 'a.txt');
    expect((await git.status(d)).length).toBe(0);
    await git.restoreFrom(d, undo, 'a.txt');
    expect(git.readText(d, 'a.txt').content).toBe('edited\n');
  });

  it('diffs untracked files as all-added and refuses escaping paths', async () => {
    const d = repo();
    writeFileSync(join(d, 'n.txt'), 'x\ny\n');
    const { diff } = await git.fileDiff(d, 'n.txt');
    expect(diff).toContain('+x');
    await expect(git.fileDiff(d, '../etc/passwd')).rejects.toThrow(/escapes/);
  });

  it('parses rename numstat entries', () => {
    const m = git.parseNumstatZ('3\t1\t\0old.txt\0new.txt\0' + '-\t-\timg.png\0');
    expect(m.get('new.txt')).toEqual({ added: 3, removed: 1 });
    expect(m.get('img.png')).toEqual({ added: null, removed: null });
  });

  it('searches files and folders for @-mentions, ignoring gitignored ones', async () => {
    const d = repo();
    mkdirSync(join(d, 'lib', 'chat'), { recursive: true });
    writeFileSync(join(d, 'lib', 'chat', 'chat_tab.dart'), 'x');
    writeFileSync(join(d, 'lib', 'main.dart'), 'x');
    mkdirSync(join(d, 'build'));
    writeFileSync(join(d, 'build', 'chat.bin'), 'x');
    const r = await git.searchFiles(d, 'chat');
    expect(r[0]).toEqual({ path: 'lib/chat', dir: true });
    expect(r.map((x) => x.path)).toContain('lib/chat/chat_tab.dart');
    expect(r.some((x) => x.path.startsWith('build'))).toBe(false);
    expect(git.rankPaths(['lib/main.dart', 'main.dart', 'lib/domain.dart'], 'main')).toEqual(['main.dart', 'lib/main.dart', 'lib/domain.dart']);
  });

  it('reads attachments with line ranges and refuses escaping paths', () => {
    const d = repo();
    writeFileSync(join(d, 'f.txt'), 'l1\nl2\nl3\nl4\n');
    expect(git.readAttachment(d, { path: 'f.txt', startLine: 2, endLine: 3 })).toEqual({ path: 'f.txt', lines: '2-3', body: 'l2\nl3' });
    expect(git.readAttachment(d, { path: 'f.txt' }).body).toBe('l1\nl2\nl3\nl4\n');
    expect(() => git.readAttachment(d, { path: '../x' })).toThrow(/escapes/);
  });
});

describe('transcript pages', () => {
  it('splits a conversation into its newest items and the rest, without gaps or repeats', async () => {
    const { SessionManager } = await import('../src/sessions.js');
    const all = Array.from({ length: 700 }, (_, i) => ({ kind: 'user' as const, text: String(i) }));
    const mgr = Object.assign(Object.create(SessionManager.prototype), { allItems: async () => all });
    const tail = await mgr.transcriptTail('s', 40);
    expect(tail).toMatchObject({ start: 660 });
    const older = await mgr.transcript('s', undefined, tail.start);
    // Together they are the last 600, the same as asking for everything at once.
    expect([...older, ...tail.items]).toEqual(all.slice(100));
    expect(await mgr.transcript('s')).toEqual(all.slice(100));
    expect((await mgr.transcriptTail('s', 800)).start).toBe(0);
  });
});

describe('transcript', () => {
  it('strips attachment blocks from user text and keeps their paths', () => {
    const items = transcriptItems([
      { type: 'user', parent_tool_use_id: null, message: { content: [
        { type: 'text', text: '<rift-attachment path="lib/a.dart" lines="3-9">\nThe user attached lib/a.dart (lines 3-9):\ncode\n</rift-attachment>' },
        { type: 'text', text: 'fix this' },
      ] } },
    ]);
    expect(items).toEqual([{ kind: 'user', text: 'fix this', files: ['lib/a.dart#3-9'] }]);
  });
});

describe('phone uploads', () => {
  const b64 = (s: string | Buffer) => Buffer.from(s).toString('base64');

  it('turns images, PDFs and text files into prompt blocks', () => {
    const r = uploadBlocks(
      [{ mediaType: 'image/png', data: b64('png') }],
      [
        { name: 'spec.pdf', mediaType: 'application/pdf', data: b64('%PDF') },
        { name: '../notes.md', mediaType: 'text/markdown', data: b64('# hi') },
      ],
    );
    expect(r.images).toBe(1);
    expect(r.names).toEqual(['spec.pdf', 'notes.md']);
    expect(r.blocks.map((b) => b.type)).toEqual(['image', 'document', 'text']);
    expect(r.blocks[1].title).toBe('spec.pdf');
    expect(r.blocks[2].text).toContain('<rift-upload name="notes.md">');
    expect(r.blocks[2].text).toContain('# hi');
  });

  it('refuses binaries, bad image types and too many files', () => {
    expect(() => uploadBlocks([], [{ name: 'a.zip', mediaType: 'application/zip', data: b64(Buffer.from([0x50, 0x4b, 0, 0xff])) }])).toThrow(/only images, PDFs and text/);
    expect(() => uploadBlocks([], [{ name: 'x', mediaType: 'text/plain', data: 'not base64!' }])).toThrow(/Could not read/);
    const many = Array.from({ length: 9 }, () => ({ mediaType: 'image/jpeg', data: b64('j') }));
    expect(() => uploadBlocks(many, [])).toThrow(/At most 8 images/);
  });

  it('shows uploads and image counts in the transcript', () => {
    const r = uploadBlocks([{ mediaType: 'image/png', data: b64('png') }], [{ name: 'log.txt', mediaType: 'text/plain', data: b64('boom') }]);
    const items = transcriptItems([
      { type: 'user', parent_tool_use_id: null, message: { content: [...r.blocks, { type: 'text', text: 'why?' }] } },
      { type: 'user', parent_tool_use_id: null, message: { content: [{ type: 'image', source: {} }] } },
    ]);
    expect(items).toMatchObject([
      { kind: 'user', text: 'why?', uploads: ['log.txt'], images: 1 },
      { kind: 'user', text: '', images: 1 },
    ]);
    // The second image has no base64 source, so it can't be previewed.
    expect(items[1].attachments).toBeUndefined();
  });

  it('gives attachments the same refs live and in the transcript, with their data', () => {
    const r = uploadBlocks([{ mediaType: 'image/png', data: b64('png') }], [
      { name: 'a.pdf', mediaType: 'application/pdf', data: b64('%PDF') },
      { name: 'log.txt', mediaType: 'text/plain', data: b64('line1\nline2') },
    ]);
    const content = [...r.blocks, { type: 'text', text: 'look' }];
    const live = blockAttachments(content);
    expect(live.map((a) => [a.kind, a.name, a.size])).toEqual([['image', 'Image 1', 3], ['pdf', 'a.pdf', 4], ['text', 'log.txt', 11]]);
    expect(Buffer.from(live[2].data, 'base64').toString()).toBe('line1\nline2');
    const seen: string[] = [];
    const items = transcriptItems([{ type: 'user', parent_tool_use_id: null, message: { content } }], (a) => seen.push(a.ref));
    expect(items[0].attachments?.map((a) => a.ref)).toEqual(live.map((a) => a.ref));
    expect(seen).toEqual(live.map((a) => a.ref));
    expect(JSON.stringify(items)).not.toContain(live[0].data); // refs only, no bytes
  });

  it('lists the images a tool returned, without their bytes', () => {
    const image = { type: 'image', source: { type: 'base64', media_type: 'image/png', data: b64('shot') } };
    const content = [{ type: 'text', text: 'Took a screenshot' }, image];
    const live = resultImages(content);
    expect(live.map((a) => [a.kind, a.name, a.size])).toEqual([['image', 'Image 1', 4]]);
    expect(resultImages('plain output')).toEqual([]);
    const seen: string[] = [];
    const items = transcriptItems([
      { type: 'assistant', parent_tool_use_id: null, message: { content: [
        { type: 'tool_use', id: 't1', name: 'Read', input: { file_path: '/tmp/shot.png' } },
        { type: 'tool_use', id: 't2', name: 'Bash', input: { command: 'ls' } },
      ] } },
      { type: 'user', parent_tool_use_id: null, message: { content: [
        { type: 'tool_result', tool_use_id: 't1', content },
        { type: 'tool_result', tool_use_id: 't2', content: 'a.txt' },
      ] } },
    ], (a) => seen.push(a.ref));
    expect(items).toHaveLength(2);
    expect(items[0]).toMatchObject({ kind: 'tool', output: 'Took a screenshot' });
    expect(items[0].attachments?.map((a) => a.ref)).toEqual(live.map((a) => a.ref));
    expect(items[1].attachments).toBeUndefined();
    expect(seen).toEqual(live.map((a) => a.ref));
    expect(JSON.stringify(items)).not.toContain(live[0].data);
  });

  it('evicts least recently used attachments past its size budget', () => {
    const store = new AttachmentStore(10);
    const a = (ref: string) => ({ ref, kind: 'image' as const, name: ref, mediaType: 'image/png', size: 3, data: 'AAAA' });
    store.put(a('x'));
    store.put(a('y'));
    store.get('x');
    store.put(a('z'));
    expect(store.get('y')).toBeUndefined();
    expect(store.get('x')?.ref).toBe('x');
    expect(store.get('z')?.ref).toBe('z');
  });
});

describe('quota guard', () => {
  let n: NullNotifier;
  let q: QuotaGuard;
  let bus: EventBus;
  beforeEach(() => {
    const db = openDb(':memory:');
    bus = new EventBus(db);
    n = new NullNotifier();
    q = new QuotaGuard(db, bus, n);
  });

  it('stops and notifies on a rejected rate_limit_event, blocks sends until reset', () => {
    const resetsAt = Math.floor(Date.now() / 1000) + 3600;
    expect(q.onRateLimit({ status: 'rejected', resetsAt, rateLimitType: 'five_hour' })).toBe(true);
    expect(q.get().status).toBe('exhausted');
    expect(q.get().resetsAt).toBe(resetsAt * 1000);
    expect(() => q.assertCanSend()).toThrow(/quota/i);
    expect(n.sent[0].title).toMatch(/quota reached/i);
    // a second signal does not spam
    q.onRateLimit({ status: 'rejected', resetsAt });
    expect(n.sent.length).toBe(1);
  });

  it('treats a switch to extra usage as a stop', () => {
    expect(q.onRateLimit({ status: 'allowed', isUsingOverage: true })).toBe(true);
    expect(q.get().status).toBe('exhausted');
    expect(n.sent[0].body).toMatch(/extra/i);
  });

  it('warns once per window and recovers after reset time', () => {
    const resetsAt = Math.floor(Date.now() / 1000) + 10;
    q.onRateLimit({ status: 'allowed_warning', utilization: 85, resetsAt, rateLimitType: 'five_hour' });
    q.onRateLimit({ status: 'allowed_warning', utilization: 87, resetsAt, rateLimitType: 'five_hour' });
    expect(n.sent.filter((s) => /low/i.test(s.title)).length).toBe(1);
    q.onRateLimit({ status: 'rejected', resetsAt: Math.floor(Date.now() / 1000) - 1 });
    expect(q.get().status).toBe('ok'); // reset time already passed
    expect(n.sent.some((s) => /available again/i.test(s.title))).toBe(true);
  });

  it('clears a stale warning once its window resets and fixes saved fractions', () => {
    const db = openDb(':memory:');
    kvSet(db, 'quota', { status: 'warning', resetsAt: Date.now() + 60_000, utilization: 0.98, updatedAt: Date.now() });
    const g = new QuotaGuard(db, new EventBus(db), n);
    expect(g.get()).toMatchObject({ status: 'warning', utilization: 98 });
    kvSet(db, 'quota', { status: 'warning', resetsAt: Date.now() - 1, utilization: 98, updatedAt: Date.now() });
    expect(new QuotaGuard(db, new EventBus(db), n).get().status).toBe('ok');
    expect(n.sent.some((s) => /available again/i.test(s.title))).toBe(false);
  });

  it('recognises limit text formats', () => {
    expect(looksLikeLimit('Claude AI usage limit reached|1712345678')).toBe(true);
    expect(looksLikeLimit("You've hit your limit · resets 3pm")).toBe(true);
    expect(looksLikeLimit('All good')).toBe(false);
    expect(parseResetFromText('usage limit reached|1712345678')).toBe(1712345678000);
    const now = new Date('2026-11-15T10:00:00');
    expect(new Date(parseResetFromText('resets 3pm', now)!).getHours()).toBe(15);
    expect(new Date(parseResetFromText('resets at 9:30am', now)!).getDate()).toBe(16);
  });
});

describe('subscription env', () => {
  it('strips API keys and third-party provider switches', () => {
    const env = subscriptionEnv({ PATH: '/bin', ANTHROPIC_API_KEY: 'sk', ANTHROPIC_AUTH_TOKEN: 't', CLAUDE_CODE_USE_BEDROCK: '1', HOME: '/h' });
    expect(Object.keys(env).filter((k) => k.startsWith('ANTHROPIC'))).toEqual([]);
    expect(env.CLAUDE_CODE_USE_BEDROCK).toBeUndefined();
    expect(env.HOME).toBe('/h');
  });

  it('strips model overrides that would bypass pinning', () => {
    const env = subscriptionEnv({ ANTHROPIC_MODEL: 'x', ANTHROPIC_DEFAULT_OPUS_MODEL: 'y', CLAUDE_CODE_SUBAGENT_MODEL: 'z', PATH: '/bin' });
    expect(env).toEqual({ PATH: '/bin' });
  });
});

describe('session guardrails', () => {
  it('pins aliases to exact model IDs and keeps suffixes', () => {
    expect(pinModel(undefined)).toBe(DEFAULT_MODEL);
    expect(pinModel('opus')).toBe('claude-opus-5-5');
    expect(pinModel('default')).toBe(DEFAULT_MODEL);
    expect(pinModel('sonnet[1m]')).toBe('claude-sonnet-5-5[1m]');
    expect(pinModel('claude-haiku-5-5')).toBe('claude-haiku-5-5');
  });

  it('limits turns, tools and MCP by default', () => {
    const g = sessionGuardrails({ model: 'opus', maxTurns: 40, tools: DEFAULT_TOOLS, extraMcp: false } as RiftConfig);
    expect(g.model).toBe('claude-opus-5-5');
    expect(g.maxTurns).toBe(40);
    expect(g.strictMcpConfig).toBe(true);
    expect(g.tools).not.toContain('Agent');
    expect(g.tools).not.toContain('Skill');
    expect(g.tools).toContain('ExitPlanMode');
  });

  it('adds ToolSearch when connectors are on so their tools stay deferred', () => {
    const base = { model: 'opus', maxTurns: 40, tools: DEFAULT_TOOLS, extraMcp: false } as RiftConfig;
    expect(sessionGuardrails({ ...base, connectors: true }).tools).toContain('ToolSearch');
    expect(sessionGuardrails({ ...base, connectors: true }).strictMcpConfig).toBe(true);
    expect(sessionGuardrails({ ...base, connectors: false }).tools).not.toContain('ToolSearch');
    expect(DEFAULT_TOOLS).not.toContain('ToolSearch');
  });

  it('adds Agent only when subagents are allowed, once; allowed by default', () => {
    const base = { model: 'opus', maxTurns: 40, tools: DEFAULT_TOOLS, extraMcp: false, connectors: false } as RiftConfig;
    expect(sessionGuardrails(base).tools).not.toContain('Agent');
    expect(sessionGuardrails({ ...base, subagents: true }).tools).toContain('Agent');
    const twice = sessionGuardrails({ ...base, subagents: true, tools: [...DEFAULT_TOOLS, 'Agent'] }).tools!;
    expect(twice.filter((t) => t === 'Agent')).toHaveLength(1);
    expect(DEFAULT_TOOLS).not.toContain('Agent');
    expect(defaults().subagents).toBe(true);
  });

  it('caches connectors and shares one discovery between callers', async () => {
    let calls = 0;
    const cache = new ConnectorCache(async () => {
      calls++;
      return { 'claude.ai ClickUp': { type: 'claudeai-proxy', url: 'https://mcp.clickup.com/mcp', id: 'x' } } as any;
    });
    expect(cache.current()).toBeUndefined();
    const [a, b] = await Promise.all([cache.refresh(), cache.refresh()]);
    expect(calls).toBe(1);
    expect(a).toBe(b);
    expect(Object.keys(cache.current()!)).toEqual(['claude.ai ClickUp']);
    expect(calls).toBe(1);
  });

  it('keeps the last connectors when discovery fails', async () => {
    let fail = false;
    const cache = new ConnectorCache(async () => {
      if (fail) throw new Error('offline');
      return { c: { type: 'claudeai-proxy', url: 'u', id: 'i' } } as any;
    });
    await cache.refresh();
    fail = true;
    expect(Object.keys(await cache.refresh())).toEqual(['c']);
  });

  it('keys the model picker by pinned IDs without a duplicate Default row', () => {
    const list = pinnedModelList([
      { value: 'default', displayName: 'Default (recommended)', description: '' },
      { value: 'opus', displayName: 'Opus 5.5', description: '' },
      { value: 'fable', displayName: 'Fable 5.2', description: '' },
      { value: 'claude-opus-4-8', displayName: 'Opus 4.8', description: '' },
    ] as any);
    expect(list.map((m) => [m.value, m.displayName])).toEqual([
      ['claude-opus-5-5', 'Opus 5.5'],
      ['claude-fable-5-2', 'Fable 5.2'],
      ['claude-opus-4-8', 'Opus 4.8'],
    ]);
  });

  it('follows the aliases Claude Code reports, so new models show up without a release', () => {
    const list = pinnedModelList([
      { value: 'default', resolvedModel: 'claude-opus-5-6', displayName: 'Default (recommended)', description: '' },
      { value: 'opus', resolvedModel: 'claude-opus-5-6', displayName: 'Opus 5.6', description: '' },
      { value: 'claude-opus-5-5', resolvedModel: 'claude-opus-5-5', displayName: 'Opus 5.5', description: '' },
      { value: 'sonnet', resolvedModel: 'sonnet', displayName: 'Sonnet', description: '' },
    ] as any);
    expect(list.map((m) => [m.value, m.displayName])).toEqual([
      ['claude-opus-5-6', 'Opus 5.6'],
      ['claude-opus-5-5', 'Opus 5.5'],
      ['claude-sonnet-5-5', 'Sonnet'],
    ]);
    expect(pinModel('opus[1m]')).toBe('claude-opus-5-6[1m]');
    expect(pinModel(undefined)).toBe('claude-opus-5-6');
    learnModelAliases([{ value: 'default', resolvedModel: DEFAULT_MODEL }, { value: 'opus', resolvedModel: 'claude-opus-5-5' }]);
  });

  it('summarises cumulative cost per model from a result message', () => {
    const s = costSummary({
      total_cost_usd: 0.25,
      modelUsage: { 'claude-opus-5-5': { inputTokens: 4, outputTokens: 500, cacheReadInputTokens: 1000, cacheCreationInputTokens: 200, costUSD: 0.2499 } },
    });
    expect(s.costUsd).toBe(0.25);
    expect(s.models).toEqual([{ model: 'claude-opus-5-5', input: 4, output: 500, cacheRead: 1000, cacheWrite: 200, costUsd: 0.2499 }]);
  });
});

describe('h264', () => {
  const nal = (type: number, firstSlice = true) => Buffer.from([0, 0, 0, 1, type, firstSlice ? 0x88 : 0x08, 1, 2]);

  it('groups NALs into access units regardless of chunking', () => {
    const stream = Buffer.concat([nal(7), nal(8), nal(5), nal(1), nal(1, false), nal(1)]);
    const frames: Array<[number[], boolean]> = [];
    const s = new AnnexBSplitter((f, k) => frames.push([nalTypes(f), k]));
    for (let i = 0; i < stream.length; i += 3) s.push(stream.subarray(i, i + 3));
    s.flush();
    expect(frames).toEqual([
      [[7, 8, 5], true],
      [[1, 1], false],
      [[1], false],
    ]);
  });

  it('detects PLI/FIR in compound RTCP', () => {
    const rr = Buffer.from([0x80, 201, 0, 1, 0, 0, 0, 1]);
    const pli = Buffer.from([0x81, 206, 0, 2, 0, 0, 0, 1, 0, 0, 0, 2]);
    const nack = Buffer.from([0x81, 205, 0, 2, 0, 0, 0, 1, 0, 0, 0, 2]);
    expect(isKeyframeRequest(Buffer.concat([rr, pli]))).toBe(true);
    expect(isKeyframeRequest(Buffer.concat([rr, nack]))).toBe(false);
  });
});

describe('transcript', () => {
  it('flattens messages, attaches tool results and drops harness-injected text', async () => {
    const { transcriptItems } = await import('../src/sessions.js');
    const items = transcriptItems([
      { type: 'user', parent_tool_use_id: null, message: { content: 'Fix the bug<system-reminder>internal</system-reminder>' } },
      { type: 'assistant', parent_tool_use_id: null, message: { content: [{ type: 'text', text: 'Looking.' }, { type: 'tool_use', id: 't1', name: 'Bash', input: { command: 'ls' } }] } },
      { type: 'user', parent_tool_use_id: null, message: { content: [{ type: 'tool_result', tool_use_id: 't1', content: 'a.txt', is_error: false }] } },
      { type: 'assistant', parent_tool_use_id: 't1', message: { content: [{ type: 'text', text: 'subagent noise' }] } },
      { type: 'user', parent_tool_use_id: null, message: { content: '<command-name>/compact</command-name><command-args></command-args>' } },
      { type: 'user', parent_tool_use_id: null, message: { content: '<local-command-stdout>done</local-command-stdout>' } },
    ]);
    expect(items).toEqual([
      { kind: 'user', text: 'Fix the bug' },
      { kind: 'assistant', text: 'Looking.' },
      { kind: 'tool', id: 't1', name: 'Bash', input: { command: 'ls' }, output: 'a.txt', isError: false },
      { kind: 'user', text: '/compact' },
    ]);
  });
});

describe('usage', () => {
  it('normalises the SDK usage payload into windows', async () => {
    const { normalizeUsage } = await import('../src/usage.js');
    const u = normalizeUsage({
      subscription_type: 'pro',
      rate_limits_available: true,
      rate_limits: {
        five_hour: { utilization: 88, resets_at: '2026-11-15T12:20:00.379392+00:00' },
        seven_day: { utilization: 45.4, resets_at: '2026-11-17T11:00:00+00:00' },
        model_scoped: [{ display_name: 'Fable', utilization: 0, resets_at: '2026-11-17T11:00:00+00:00' }],
        extra_usage: { is_enabled: false },
        limits: [{ kind: 'session', severity: 'warning' }],
      },
    }, 1);
    expect(u.available).toBe(true);
    expect(u.windows.map((w) => [w.key, w.usedPercent, w.severity])).toEqual([['five_hour', 88, 'warning'], ['seven_day', 45, undefined], ['model:Fable', 0, undefined]]);
    expect(u.windows[0].resetsAt).toBe(Date.parse('2026-11-15T12:20:00.379Z'));
    expect(u.extraUsageEnabled).toBe(false);
    expect(normalizeUsage({ rate_limits_available: false }).available).toBe(false);
  });
});

describe('usage reconcile', () => {
  const now = 1_000_000_000_000;
  const hour = 3_600_000;
  const snap = (windows: UsageSnapshot['windows'], available = true): UsageSnapshot => ({ available, windows, fetchedAt: now });
  const prev = snap([
    { key: 'five_hour', label: 'S', usedPercent: 34, resetsAt: now + 2 * hour },
    { key: 'seven_day', label: 'W', usedPercent: 48, resetsAt: now + 48 * hour },
  ]);

  it('keeps higher usage when a read reports less for the same window', () => {
    const r = reconcileUsage(prev, snap([
      { key: 'five_hour', label: 'S', usedPercent: 0, resetsAt: now + 2 * hour },
      { key: 'seven_day', label: 'W', usedPercent: 50, resetsAt: now + 48 * hour },
    ]), now);
    expect(r.windows.map((w) => w.usedPercent)).toEqual([34, 50]);
    expect(r.stale).toBe(true);
  });

  it('carries over a window that vanished before its reset, and keeps the last good snapshot when unavailable', () => {
    const r = reconcileUsage(prev, snap([{ key: 'seven_day', label: 'W', usedPercent: 48, resetsAt: now + 48 * hour }]), now);
    expect(r.windows.find((w) => w.key === 'five_hour')?.usedPercent).toBe(34);
    expect(r.stale).toBe(true);
    const u = reconcileUsage(prev, { available: false, windows: [], fetchedAt: now + 1, error: 'offline' }, now);
    expect(u).toMatchObject({ available: true, stale: true, fetchedAt: now, error: 'offline' });
  });

  it('accepts a real reset: new window, or the old one already past its reset time', () => {
    const fresh = reconcileUsage(prev, snap([
      { key: 'five_hour', label: 'S', usedPercent: 2, resetsAt: now + 7 * hour },
      { key: 'seven_day', label: 'W', usedPercent: 48, resetsAt: now + 48 * hour },
    ]), now);
    expect(fresh.windows[0].usedPercent).toBe(2);
    expect(fresh.stale).toBeUndefined();
    const later = now + 3 * hour;
    const gone = reconcileUsage(prev, snap([{ key: 'seven_day', label: 'W', usedPercent: 49, resetsAt: now + 48 * hour }]), later);
    expect(gone.windows.map((w) => w.key)).toEqual(['seven_day']);
    expect(gone.stale).toBeUndefined();
  });
});

describe('launch.json configurations', () => {
  it('strips comments and trailing commas but not string contents', () => {
    expect(JSON.parse(stripJsonc('{ // c\n "a": "http://x/*y*/", /* b */ "b": [1,], }'))).toEqual({ a: 'http://x/*y*/', b: [1] });
  });

  it('reads Dart configs, keeps paths inside the project, builds flutter args', () => {
    const dir = realpathSync(mkdtempSync(join(tmpdir(), 'rift-launch-')));
    mkdirSync(join(dir, '.vscode'));
    writeFileSync(join(dir, '.vscode', 'launch.json'), `{
      // comment
      "configurations": [
        { "name": "Staging", "type": "dart", "request": "launch", "program": "lib/main_staging.dart", "args": ["--flavor", "staging"], "flutterMode": "profile" },
        { "name": "App", "type": "dart", "cwd": "\${workspaceFolder}/app", "toolArgs": ["--dart-define=X=1"], "env": { "A": "b" } },
        { "name": "Escape", "type": "dart", "cwd": "../elsewhere" },
        { "name": "Node", "type": "node", "request": "launch" },
      ],
    }`);
    const cfgs = readLaunchConfigs(dir);
    expect(cfgs.map((c) => c.name)).toEqual(['Staging', 'App']);
    expect(launchArgs(cfgs[0])).toEqual(['-t', 'lib/main_staging.dart', '--profile', '--flavor', 'staging']);
    expect(cfgs[1]).toMatchObject({ cwd: 'app', mode: 'debug', env: { A: 'b' } });
    expect(launchArgs(cfgs[1])).toEqual(['--dart-define=X=1']);
    expect(readLaunchConfigs(join(dir, 'missing'))).toEqual([]);
  });
});

describe('rate-limit utilization', () => {
  it('turns the SDK fraction into percent', () => {
    expect(toPercent(0.92)).toBeCloseTo(92);
    expect(toPercent(1)).toBe(100);
    expect(toPercent(85)).toBe(85);
    expect(toPercent(undefined)).toBeUndefined();
  });
});

describe('device keyboard input keycodes', () => {
  it('maps all supported keys to Android and iOS HID codes', () => {
    const keys = ['enter', 'backspace', 'tab', 'escape', 'up', 'down', 'left', 'right', 'delete', 'space'] as const;
    for (const k of keys) {
      expect(KEYCODES[k]).toBeTypeOf('number');
      expect(NAMED_KEYS[k]).toBeTypeOf('number');
    }
    expect(KEYCODES.up).toBe(19);
    expect(KEYCODES.down).toBe(20);
    expect(KEYCODES.left).toBe(21);
    expect(KEYCODES.right).toBe(22);
    expect(NAMED_KEYS.up).toBe(82);
    expect(NAMED_KEYS.down).toBe(81);
    expect(NAMED_KEYS.left).toBe(80);
    expect(NAMED_KEYS.right).toBe(79);
  });
});

describe('device picker short list', () => {
  const ios = (id: string, name: string, state: Device['state'] = 'shutdown'): Device => ({ id, name, state, platform: 'ios', os: 'iOS 27.0' });
  const avd = (id: string, state: Device['state'] = 'shutdown'): Device => ({ id, avd: id, name: id, state, platform: 'android' });

  it('shows only running devices for a platform that has some', () => {
    const all = [ios('a', 'iPhone 18 Pro', 'booted'), ios('b', 'iPhone Duo'), ios('c', 'iPad Air'), avd('emulator-5554', 'booted'), avd('Tablet')];
    expect(pickerDevices(all).map((d) => d.id)).toEqual(['a', 'emulator-5554']);
  });

  it('falls back to the most recently used device per platform when none runs', () => {
    // Input is sorted most recent first, as listIos/listAndroid return it.
    const all = [ios('c', 'iPad Air'), ios('a', 'iPhone 18 Pro'), ios('b', 'iPhone Duo'), avd('Pixel_9'), avd('Tablet')];
    expect(pickerDevices(all).map((d) => d.id)).toEqual(['a', 'Pixel_9']);
  });

  it('keeps booting devices and handles a platform with no devices', () => {
    expect(pickerDevices([ios('a', 'iPhone 17', 'booting'), ios('b', 'iPhone Duo')]).map((d) => d.id)).toEqual(['a']);
    expect(pickerDevices([avd('Pixel_9', 'booting'), avd('Tablet')]).map((d) => d.id)).toEqual(['Pixel_9']);
  });
});

describe('edit patches', () => {
  it('diffs an Edit by line, with counts and trimmed context', () => {
    const p = patchFromInput('Edit', { file_path: '/p/lib/a.dart', old_string: 'a\nb\nc\nd\ne\nf\ng\nh\ni', new_string: 'a\nb\nc\nd\nE\nf\ng\nh\ni' }, '/p')!;
    expect(p.path).toBe('lib/a.dart');
    expect([p.added, p.removed]).toEqual([1, 1]);
    expect(p.hunks).toEqual([{ oldStart: 0, newStart: 0, lines: [' b', ' c', ' d', '-e', '+E', ' f', ' g', ' h'] }]);
  });

  it('shows a Write as added lines and ignores non-edit or truncated input', () => {
    const p = patchFromInput('Write', { file_path: 'x.ts', content: 'one\ntwo\n' })!;
    expect(p.hunks[0].lines).toEqual(['+one', '+two']);
    expect(p.added).toBe(2);
    expect(patchFromInput('Read', { file_path: 'x.ts' })).toBeUndefined();
    expect(patchFromInput('Edit', { _truncated: true, preview: '' })).toBeUndefined();
  });

  it('takes real hunks from the tool result, and a created file from its content', () => {
    const r = patchFromResult({ filePath: '/p/a.ts', structuredPatch: [{ oldStart: 3, oldLines: 2, newStart: 3, newLines: 2, lines: [' x', '-y', '+z', '\\ No newline at end of file'] }] }, '/p')!;
    expect(r).toEqual({ path: 'a.ts', added: 1, removed: 1, hunks: [{ oldStart: 3, newStart: 3, lines: [' x', '-y', '+z'] }] });
    const c = patchFromResult({ type: 'create', filePath: '/p/n.ts', content: 'a\nb', structuredPatch: [] }, '/p')!;
    expect(c).toMatchObject({ path: 'n.ts', added: 2, created: true, hunks: [{ newStart: 1, lines: ['+a', '+b'] }] });
    expect(patchFromResult({ filePath: 'a.ts' })).toBeUndefined();
  });

  it('caps big patches', () => {
    const p = patchFromInput('Write', { file_path: 'big.txt', content: Array.from({ length: 1000 }, (_, i) => `l${i}`).join('\n') })!;
    expect(p.added).toBe(1000);
    expect(p.hunks[0].lines.length).toBe(300);
    expect(p.truncated).toBe(true);
  });

  it('carries patches on transcript tool items', () => {
    const items = transcriptItems([
      { type: 'assistant', parent_tool_use_id: null, message: { content: [{ type: 'tool_use', id: 't1', name: 'Edit', input: { file_path: '/p/a.ts', old_string: 'a', new_string: 'b' } }] } },
    ], undefined, '/p');
    expect(items[0].patch).toMatchObject({ path: 'a.ts', added: 1, removed: 1 });
  });
});

describe('bash file changes', () => {
  it('skips snapshots for clearly read-only commands', () => {
    for (const c of ['cat a.ts', 'sed -n 1,20p src/x.ts', 'grep -rn foo src | head', 'cd app && git diff --stat', 'git -C x log -3', 'ls 2>/dev/null; wc -l a b', 'find . -name "*.ts"', 'echo hi >/dev/null 2>&1'])
      expect(bashMayWrite(c), c).toBe(false);
    for (const c of ["sed -i '' s/a/b/ x.ts", 'python3 - <<EOF\nopen("a","w")\nEOF', 'echo x > a.txt', 'cat >> notes.md <<EOF', 'git checkout main', 'npm install', 'dart format lib', 'find . -name x -delete', 'rm a.ts'])
      expect(bashMayWrite(c), c).toBe(true);
  });

  it('reads a unified diff with line numbers', () => {
    const p = patchFromUnified('a.ts', 'diff --git a/a.ts b/a.ts\nindex 1..2\n--- a/a.ts\n+++ b/a.ts\n@@ -3,2 +3,2 @@ fn\n x\n-y\n+z\n');
    expect(p).toEqual({ path: 'a.ts', added: 1, removed: 1, hunks: [{ oldStart: 3, newStart: 3, lines: [' x', '-y', '+z'] }] });
  });
});

describe('withBashFiles', () => {
  it('puts stored tool.files back on their Bash calls', () => {
    const f = { path: 'lib/a.dart', added: 1, removed: 0, hunks: [] } as any;
    const items = withBashFiles(
      [{ kind: 'tool', id: 't1', name: 'Bash' }, { kind: 'tool', id: 't2', name: 'Bash' }, { kind: 'assistant', text: 'x' }],
      [{ id: 't1', files: [f], more: 2 }, { id: 'gone', files: [f] }],
    );
    expect(items[0].changed).toEqual([f]);
    expect(items[0].more).toBe(2);
    expect(items[1].changed).toBeUndefined();
  });
});


describe('truncateInput', () => {
  it('drops attachment base64 but keeps the email fields', () => {
    const big = 'A'.repeat(40_000);
    const out = truncateInput({ to: ['a@b.c'], subject: 'Hi', body: 'Hello', attachments: [{ filename: 'x.pdf', mimeType: 'application/pdf', content: big }] }) as any;
    expect(out._truncated).toBeUndefined();
    expect(out.subject).toBe('Hi');
    expect(out.attachments[0]).toEqual({ filename: 'x.pdf', mimeType: 'application/pdf', size: 30_000 });
  });
  it('leaves other inputs alone', () => {
    expect(truncateInput({ command: 'ls' })).toEqual({ command: 'ls' });
  });
});
