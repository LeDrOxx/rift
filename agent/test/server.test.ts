import { describe, expect, it, beforeAll, afterAll } from 'vitest';
import { mkdtempSync, mkdirSync, writeFileSync, realpathSync, rmSync, symlinkSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { execFileSync } from 'node:child_process';
import { request } from 'node:http';
import WebSocket from 'ws';

// Isolate ~/.rift for this test run before importing the server.
const home = realpathSync(mkdtempSync(join(tmpdir(), 'rift-home-')));
process.env.RIFT_HOME = home;
const { RiftServer } = await import('../src/server.js');
const { openDb } = await import('../src/db.js');
const { NullNotifier } = await import('../src/notify.js');

const PORT = 17000 + Math.floor(Math.random() * 1000);
const root = realpathSync(mkdtempSync(join(tmpdir(), 'rift-root-')));
const repo = join(root, 'demo');
let server: InstanceType<typeof RiftServer>;

class Client {
  ws!: WebSocket;
  private id = 0;
  private waiting = new Map<number, (m: any) => void>();
  events: any[] = [];
  async open(): Promise<void> {
    this.ws = new WebSocket(`ws://127.0.0.1:${PORT}/ws`);
    this.ws.on('message', (raw) => {
      const m = JSON.parse(String(raw));
      if (m.id !== undefined && this.waiting.has(m.id)) {
        this.waiting.get(m.id)!(m);
        this.waiting.delete(m.id);
      } else if (m.method === 'event') this.events.push(m.params);
    });
    await new Promise((r) => this.ws.once('open', r));
  }
  call(method: string, params: unknown = {}): Promise<any> {
    const id = ++this.id;
    this.ws.send(JSON.stringify({ jsonrpc: '2.0', id, method, params }));
    return new Promise((res, rej) =>
      this.waiting.set(id, (m) => (m.error ? rej(Object.assign(new Error(m.error.message), { code: m.error.code })) : res(m.result))),
    );
  }
}

function adminPairCode(): Promise<string> {
  return new Promise((resolve, reject) => {
    const req = request({ socketPath: join(home, 'admin.sock'), path: '/pair-code', method: 'POST' }, (res) => {
      let b = '';
      res.on('data', (c) => (b += c));
      res.on('end', () => resolve(JSON.parse(b).code));
    });
    req.on('error', reject);
    req.end('{}');
  });
}

beforeAll(async () => {
  mkdirSync(repo);
  execFileSync('git', ['-C', repo, 'init', '-q', '-b', 'main']);
  writeFileSync(join(repo, 'pubspec.yaml'), 'name: demo\n');
  const cfg = { port: PORT, allowedRoots: [root], ntfyTopic: 't', ntfyServer: 'http://127.0.0.1:1', notifications: false, permissionMode: 'default' as const, autoHotReload: true };
  server = new RiftServer(openDb(':memory:'), cfg, new NullNotifier() as any);
  await server.listen();
});

afterAll(async () => {
  await server.close();
});

describe('server', () => {
  it('leaves connections that never signed in out of the list, then closes them', async () => {
    const c = new Client();
    await c.open();
    const s = server as any;
    expect(s.conns.size).toBeGreaterThan(0);
    expect(s.signedIn()).toEqual([]);
    const closed = new Promise((r) => c.ws.once('close', r));
    s.heartbeat();
    expect(s.conns.size).toBeGreaterThan(0);
    for (const conn of s.conns.values()) Object.assign(conn, { alive: true, connectedAt: Date.now() - 61_000 });
    s.heartbeat();
    await closed;
  });

  it('rejects unauthenticated calls and wrong protocol versions', async () => {
    const c = await new Client();
    await c.open();
    await expect(c.call('projects.list')).rejects.toMatchObject({ code: 'UNAUTHENTICATED' });
    await expect(c.call('hello', { protocolVersion: 99 })).rejects.toMatchObject({ code: 'PROTOCOL' });
    await expect(c.call('hello', { protocolVersion: 1, token: 'x'.repeat(43) })).rejects.toMatchObject({ code: 'BAD_TOKEN' });
    c.ws.close();
  });

  it('pairs via a one-time code, lists and opens projects, replays missed events', async () => {
    const c = new Client();
    await c.open();
    const code = await adminPairCode();
    const { token } = await c.call('pair.claim', { code, deviceName: 'Test iPhone' });
    await expect(c.call('pair.claim', { code, deviceName: 'again' })).rejects.toMatchObject({ code: 'BAD_CODE' });
    const hello = await c.call('hello', { protocolVersion: 1, token });
    expect(hello.paired).toBe(true);

    const projects = await c.call('projects.list');
    expect(projects.map((p: any) => p.path)).toContain(repo);
    await expect(c.call('projects.open', { path: '/etc' })).rejects.toMatchObject({ code: 'FORBIDDEN' });
    const opened = await c.call('projects.open', { path: repo });
    expect(opened.project.kind).toBe('flutter');

    // new folders in a project, never outside it
    expect(await c.call('fs.mkdir', { project: repo, path: '', name: 'docs' })).toEqual({ path: 'docs' });
    expect(await c.call('fs.mkdir', { project: repo, path: 'docs', name: 'img' })).toEqual({ path: 'docs/img' });
    symlinkSync(root, join(repo, 'docs', 'out'));
    await expect(c.call('fs.mkdir', { project: repo, path: 'docs/out', name: 'x' })).rejects.toMatchObject({ code: 'FORBIDDEN' });
    await expect(c.call('fs.mkdir', { project: repo, path: '..', name: 'x' })).rejects.toMatchObject({ code: 'FORBIDDEN' });
    rmSync(join(repo, 'docs'), { recursive: true });

    // history: a repo without commits, and hashes only
    expect(await c.call('changes.log', { project: repo })).toMatchObject({ isRepo: true, commits: [], hasMore: false });
    await expect(c.call('changes.show', { project: repo, sha: '--help' })).rejects.toMatchObject({ code: 'BAD_TREE' });
    await expect(c.call('changes.between', { project: repo, from: 'HEAD', to: 'HEAD' })).rejects.toMatchObject({ code: 'BAD_TREE' });

    // changes.updated arrives from the watcher after a file write
    writeFileSync(join(repo, 'lib.dart'), 'void main() {}\n');
    await new Promise((r) => setTimeout(r, 1500));
    const upd = c.events.find((e) => e.type === 'changes.updated');
    expect(upd?.data.files.map((f: any) => f.path)).toContain('lib.dart');

    // …and after a commit made outside Rift, which only touches .git
    c.events.length = 0;
    execFileSync('git', ['-C', repo, 'add', '-A']);
    execFileSync('git', ['-C', repo, '-c', 'user.name=t', '-c', 'user.email=t@t', '-c', 'commit.gpgsign=false', 'commit', '-q', '-m', 'one']);
    await new Promise((r) => setTimeout(r, 1500));
    expect(c.events.filter((e) => e.type === 'changes.updated').at(-1)?.data.files).toEqual([]);
    expect(c.events.some((e) => e.type === 'changes.updated' && e.data.refs)).toBe(true);

    // the branch name follows a checkout made outside Rift
    expect(await c.call('changes.get', { project: repo })).toMatchObject({ branch: 'main' });
    c.events.length = 0;
    execFileSync('git', ['-C', repo, 'checkout', '-q', '-b', 'feature']);
    await new Promise((r) => setTimeout(r, 1500));
    expect(c.events.filter((e) => e.type === 'changes.updated').at(-1)?.data.branch).toBe('feature');
    execFileSync('git', ['-C', repo, 'checkout', '-q', '--detach']);
    expect((await c.call('changes.get', { project: repo })).branch).toMatch(/^[0-9a-f]{7,}$/);

    // durable events missed while offline are replayed on hello(lastSeq)
    const last = hello.lastSeq;
    server.bus.publish('turn.result', { subtype: 'success' }, { sessionId: 's1', project: repo });
    c.ws.close();
    const c2 = new Client();
    await c2.open();
    await c2.call('hello', { protocolVersion: 1, token, lastSeq: last });
    await new Promise((r) => setTimeout(r, 100));
    expect(c2.events.map((e) => e.type)).toContain('turn.result');
    expect((c2.ws as any).extensions).toContain('permessage-deflate');

    // …only for the chats the phone names, when it does
    server.bus.publish('turn.result', { subtype: 'success' }, { sessionId: 's2', project: repo });
    for (const [replaySessions, seen] of [[['s2'], ['s2']], [[], []]] as const) {
      const c3 = new Client();
      await c3.open();
      await c3.call('hello', { protocolVersion: 1, token, lastSeq: last, replaySessions });
      await new Promise((r) => setTimeout(r, 100));
      expect(c3.events.filter((e) => e.type === 'turn.result').map((e) => e.sessionId)).toEqual(seen);
      c3.ws.close();
    }

    // quota guard blocks prompting
    server.quota.onRateLimit({ status: 'rejected', resetsAt: Math.floor(Date.now() / 1000) + 600 });
    const status = await c2.call('quota.get');
    expect(status.status).toBe('exhausted');
    c2.ws.close();
  });

  it('stores the preview mode picked at onboarding, broadcasts it and lists services', async () => {
    const c = new Client();
    await c.open();
    const { token } = await c.call('pair.claim', { code: await adminPairCode(), deviceName: 'Web phone' });
    const hello = await c.call('hello', { protocolVersion: 1, token });
    expect(hello.settings.previewMode).toBeNull(); // not picked yet: the app shows onboarding

    const s = await c.call('settings.set', { previewMode: 'web' });
    expect(s.previewMode).toBe('web');
    await c.call('settings.set', { previewMode: 'tv' }); // ignored
    expect((await c.call('settings.get')).previewMode).toBe('web');
    await new Promise((r) => setTimeout(r, 50));
    expect(c.events.filter((e) => e.type === 'settings.changed').at(-1)?.data.previewMode).toBe('web');
    const { readFileSync } = await import('node:fs');
    expect(JSON.parse(readFileSync(join(home, 'config.json'), 'utf8')).previewMode).toBe('web');

    writeFileSync(join(repo, 'package.json'), JSON.stringify({ scripts: { dev: 'vite' } }));
    const opened = await c.call('projects.open', { path: repo });
    expect(opened.services.services.map((x: any) => [x.name, x.state])).toEqual([['dev', 'stopped']]);
    expect(opened.browser).toBeNull();
    await expect(c.call('services.start', { project: repo, name: 'nope' })).rejects.toMatchObject({ code: 'NO_SERVICE' });
    await expect(c.call('browser.navigate', { project: repo, url: 'http://localhost:1' })).rejects.toMatchObject({ code: 'NO_PAGE' });
    c.ws.close();
  });
});
