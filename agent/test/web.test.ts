import { describe, expect, it, afterAll } from 'vitest';
import { mkdtempSync, mkdirSync, writeFileSync, realpathSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

// Keep Rift's Chrome profile out of ~/.rift during tests.
process.env.RIFT_HOME = realpathSync(mkdtempSync(join(tmpdir(), 'rift-home-')));
const { discoverServices, detectUrl, packageManager, rankOf, serviceRank, ServiceRunner } = await import('../src/services.js');
const { detectFramework } = await import('../src/frameworks.js');
const { NulSplitter } = await import('../src/stream/cdp.js');
const { ChromeBrowser, normalizeUrl, normalizeViewport, urlAllowed, VIEWPORT_PRESETS } = await import('../src/stream/browser.js');
const { frameSize } = await import('../src/stream/browserSource.js');
const { EventBus } = await import('../src/events.js');
const { openDb } = await import('../src/db.js');
const { readNodeLaunchConfigs } = await import('../src/launchConfigs.js');

const tmp = () => realpathSync(mkdtempSync(join(tmpdir(), 'rift-web-')));
const pkg = (dir: string, scripts: Record<string, string>, extra: object = {}) => {
  mkdirSync(dir, { recursive: true });
  writeFileSync(join(dir, 'package.json'), JSON.stringify({ name: 'x', scripts, ...extra }));
};

describe('service discovery', () => {
  it('finds dev scripts at the root and in app folders, with the right package manager', () => {
    const p = tmp();
    pkg(join(p, 'frontend'), { dev: 'vite', build: 'vite build' });
    writeFileSync(join(p, 'frontend', 'pnpm-lock.yaml'), '');
    pkg(join(p, 'backend'), { start: 'node server.js' });
    pkg(join(p, 'docs'), { dev: 'x' }); // not a known app folder
    const { services } = discoverServices(p);
    expect(services.map((s) => [s.name, s.cwd, s.command.join(' ')])).toEqual([
      ['frontend', 'frontend', 'pnpm run dev'],
      ['backend', 'backend', 'npm run start'],
    ]);
  });

  it('uses the root script alone when the root starts everything, else monorepo packages', () => {
    const p = tmp();
    pkg(p, { dev: 'turbo dev' }, { packageManager: 'yarn@4.1.0' });
    pkg(join(p, 'apps', 'web'), { dev: 'next dev' });
    expect(discoverServices(p).services.map((s) => s.command.join(' '))).toEqual(['yarn run dev']);

    const q = tmp();
    pkg(join(q, 'apps', 'web'), { dev: 'next dev' });
    pkg(join(q, 'apps', 'api'), { serve: 'x' });
    writeFileSync(join(q, 'bun.lock'), '');
    expect(discoverServices(q).services.map((s) => `${s.name}:${s.command.join(' ')}`)).toEqual(['api:bun run serve', 'web:bun run dev']);
    expect(packageManager(join(q, 'apps', 'web'), q)).toBe('bun');
  });

  it('prefers .rift/services.json and rejects shell strings and paths outside the project', () => {
    const p = tmp();
    pkg(p, { dev: 'vite' });
    mkdirSync(join(p, '.rift'));
    writeFileSync(
      join(p, '.rift', 'services.json'),
      JSON.stringify({
        services: [
          { name: 'api', cwd: 'backend', command: ['uvicorn', 'main:app', '--reload'], env: { PORT: 8000 }, url: 'http://localhost:8000' },
          { name: 'shell', command: 'npm run dev && rm -rf /' },
          { name: 'escape', cwd: '../..', command: ['ls'] },
        ],
      }),
    );
    const { services, errors } = discoverServices(p);
    expect(services).toEqual([{ name: 'api', cwd: 'backend', command: ['uvicorn', 'main:app', '--reload'], env: { PORT: '8000' }, url: 'http://localhost:8000', source: 'rift' }]);
    expect(errors).toHaveLength(2);
    expect(errors[0]).toMatch(/array of strings/);
    expect(errors[1]).toMatch(/outside the project/);
  });

  it('reads Node launch configurations', () => {
    const p = tmp();
    mkdirSync(join(p, '.vscode'));
    mkdirSync(join(p, 'server'));
    writeFileSync(
      join(p, '.vscode', 'launch.json'),
      `{ // comment
        "configurations": [
          { "type": "node", "request": "launch", "name": "API", "cwd": "\${workspaceFolder}/server", "runtimeExecutable": "npm", "runtimeArgs": ["run", "dev"] },
          { "type": "node", "request": "launch", "name": "Script", "program": "\${workspaceFolder}/index.js", "args": ["--port", "4000"] },
          { "type": "node", "request": "launch", "name": "Escape", "program": "/etc/passwd" },
          { "type": "node", "request": "launch", "name": "Shell", "runtimeExecutable": "npm run dev" },
          { "type": "dart", "request": "launch", "name": "Flutter" },
        ],
      }`,
    );
    expect(readNodeLaunchConfigs(p)).toEqual([
      { name: 'API', cwd: 'server', command: ['npm', 'run', 'dev'], env: {} },
      { name: 'Script', cwd: '', command: ['node', 'index.js', '--port', '4000'], env: {} },
    ]);
  });
});

describe('dev server URL detection', () => {
  it.each([
    ['  \x1b[32m➜\x1b[39m  \x1b[1mLocal\x1b[22m:   \x1b[36mhttp://localhost:\x1b[1m5173\x1b[22m/\x1b[39m', 'http://localhost:5173/'],
    ['   - Local:        http://localhost:3000', 'http://localhost:3000'],
    ['INFO:     Uvicorn running on http://0.0.0.0:8000 (Press CTRL+C to quit)', 'http://localhost:8000'],
    ['Listening on http://127.0.0.1:8080.', 'http://127.0.0.1:8080'],
    ['Server started at http://[::]:4000/api', 'http://localhost:4000/api'],
    ['Network: http://192.168.1.4:5173/', undefined],
    ['see https://vitejs.dev/config', undefined],
    ['   INFO  Server running on [http://127.0.0.1:8000].', 'http://127.0.0.1:8000'],
    ['Starting development server at http://127.0.0.1:8000/', 'http://127.0.0.1:8000/'],
    ['[Development Server (http://127.0.0.1:8000) started]', 'http://127.0.0.1:8000'],
    ['Tomcat started on port 8080 (http) with context path \'/\'', 'http://localhost:8080'],
    ['Listening on :3000', 'http://localhost:3000'],
    ['Debugger listening on ws://127.0.0.1:9229/abc', undefined],
    ['Using port 5432', undefined],
  ])('%s', (line, url) => expect(detectUrl(line)).toBe(url));
});

describe('web framework detection', () => {
  const file = (p: string, rel: string, body = '') => {
    mkdirSync(join(p, rel, '..'), { recursive: true });
    writeFileSync(join(p, rel), body);
  };
  const cmds = (p: string) => discoverServices(p).services.map((s) => `${s.name}:${s.command.join(' ')}:${rankOf(s)}`);

  it('runs Laravel with artisan and its Vite script as assets the preview skips', () => {
    const p = tmp();
    file(p, 'artisan');
    file(p, 'composer.json', '{}');
    pkg(p, { dev: 'vite', build: 'vite build' });
    expect(cmds(p)).toEqual(['laravel:php artisan serve:2', 'assets:npm run dev:0']);
  });

  it('finds Django in a backend folder with its virtualenv next to a Vite frontend', () => {
    const p = tmp();
    file(p, 'backend/manage.py');
    file(p, 'backend/.venv/bin/python');
    pkg(join(p, 'frontend'), { dev: 'vite' });
    expect(cmds(p)).toEqual(['frontend:npm run dev:2', 'backend:.venv/bin/python manage.py runserver:1']);
  });

  it.each([
    [{ 'bin/rails': '', 'bin/dev': '', Gemfile: '' }, 'rails', 'bin/dev'],
    [{ 'bin/console': '', 'composer.json': '{}', 'public/index.php': '' }, 'symfony', 'php -S 127.0.0.1:8000 -t public'],
    [{ 'requirements.txt': 'fastapi\nuvicorn', 'app/main.py': 'from fastapi import FastAPI\napi: FastAPI = FastAPI()\n' }, 'fastapi', 'python3 -m uvicorn app.main:api --reload'],
    [{ 'pyproject.toml': '[project]\ndependencies = ["Flask>=3"]', 'uv.lock': '', 'app.py': 'app = Flask(__name__)' }, 'flask', 'uv run python -m flask --app app:app run --debug'],
    [{ 'mix.exs': 'defp deps do [{:phoenix, "~> 1.7"}] end' }, 'phoenix', 'mix phx.server'],
    [{ 'go.mod': 'module x\nrequire github.com/gin-gonic/gin v1', 'cmd/server/main.go': '' }, 'go', 'go run ./cmd/server'],
    [{ 'Api.csproj': '<Project Sdk="Microsoft.NET.Sdk.Web">' }, 'dotnet', 'dotnet watch run'],
    [{ 'pom.xml': '<artifactId>spring-boot-starter-web</artifactId>', mvnw: '' }, 'spring', './mvnw spring-boot:run'],
    [{ 'deno.json': '{ "tasks": { "start": "deno run -A main.ts" } }' }, 'deno', 'deno task start'],
    [{ 'hugo.toml': '' }, 'hugo', 'hugo server'],
    [{ 'index.html': '<h1>hi</h1>' }, 'static', 'python3 -m http.server 8000 --bind 127.0.0.1'],
  ])('%o is %s', (files, id, command) => {
    const p = tmp();
    for (const [rel, body] of Object.entries(files)) file(p, rel, body);
    const fw = detectFramework(p);
    expect([fw?.id, fw?.command.join(' ')]).toEqual([id, command]);
  });

  it('ignores Go command-line tools and a Vite index.html', () => {
    const p = tmp();
    file(p, 'go.mod', 'module x');
    file(p, 'main.go', 'package main\nimport "fmt"');
    expect(detectFramework(p)).toBeUndefined();
    const q = tmp();
    file(q, 'index.html');
    pkg(q, { dev: 'vite' });
    expect(cmds(q)).toEqual(['dev:npm run dev:1']);
  });

  it('runs a relative program from the service folder', async () => {
    const p = tmp();
    file(p, 'bin/rails');
    file(p, 'bin/dev', '#!/bin/sh\necho "* Listening on http://127.0.0.1:3000"\nsleep 5\n');
    (await import('node:fs')).chmodSync(join(p, 'bin/dev'), 0o755);
    const runner = new ServiceRunner(new EventBus());
    await runner.start(p, 'rails');
    for (let i = 0; i < 50 && !runner.get(p, 'rails')?.url; i++) await new Promise((r) => setTimeout(r, 100));
    expect(runner.get(p, 'rails')?.url).toBe('http://127.0.0.1:3000');
    await runner.stop(p, 'rails');
  });
});

describe('service ranking (what the preview opens)', () => {
  it('prefers frontends over neutral names over backends', () => {
    expect(['api', 'dev', 'frontend'].sort((a, b) => serviceRank(b) - serviceRank(a))).toEqual(['frontend', 'dev', 'api']);
    expect(serviceRank('web')).toBe(2);
    expect(serviceRank('backend')).toBe(0);
    expect(serviceRank('worker')).toBe(0);
  });
});

describe('service runner', () => {
  it('detects the URL, and Stop ends the whole process group', async () => {
    const p = tmp();
    mkdirSync(join(p, '.rift'));
    // The child sleeps in the background (a grandchild of the agent), like npm → vite.
    const script = 'sleep 60 & echo "ready on http://localhost:4321"; echo $! > child.pid; wait';
    writeFileSync(join(p, '.rift', 'services.json'), JSON.stringify({ services: [{ name: 'web', command: ['/bin/sh', '-c', script] }] }));
    const bus = new EventBus(openDb(':memory:'));
    const states: string[] = [];
    bus.on('event', (e: any) => e.type === 'service.state' && states.push(e.data.state));
    const runner = new ServiceRunner(bus);
    let urlSeen: string | undefined;
    runner.onUrl = (_p, s) => (urlSeen = s.url);
    await runner.start(p, 'web');
    for (let i = 0; i < 40 && !urlSeen; i++) await new Promise((r) => setTimeout(r, 50));
    expect(urlSeen).toBe('http://localhost:4321');
    expect(runner.primaryUrl(p)).toBe('http://localhost:4321');
    const { readFileSync } = await import('node:fs');
    const childPid = Number(readFileSync(join(p, 'child.pid'), 'utf8'));
    expect(() => process.kill(childPid, 0)).not.toThrow();
    await runner.stop(p, 'web');
    await new Promise((r) => setTimeout(r, 100));
    expect(() => process.kill(childPid, 0)).toThrow();
    expect(states).toEqual(['starting', 'running', 'stopped']);
    expect(runner.logs(p, 'web').map((l) => l.line)).toContain('ready on http://localhost:4321');
  });

  it('reports a crash and an unknown service', async () => {
    const p = tmp();
    mkdirSync(join(p, '.rift'));
    writeFileSync(join(p, '.rift', 'services.json'), JSON.stringify({ services: [{ name: 'bad', command: ['/bin/sh', '-c', 'echo boom >&2; exit 3'] }] }));
    const runner = new ServiceRunner(new EventBus(openDb(':memory:')));
    await runner.start(p, 'bad');
    for (let i = 0; i < 40 && runner.get(p, 'bad')?.state !== 'crashed'; i++) await new Promise((r) => setTimeout(r, 50));
    expect(runner.get(p, 'bad')).toMatchObject({ state: 'crashed', exitCode: 3 });
    expect(runner.logs(p, 'bad').find((l) => l.error)?.line).toBe('boom');
    await expect(runner.start(p, 'nope')).rejects.toThrow(/No service/);
  });
});

describe('CDP pipe framing', () => {
  it('splits NUL-terminated messages across chunks', () => {
    const s = new NulSplitter();
    expect(s.push(Buffer.from('{"id":1}\0{"id"'))).toEqual(['{"id":1}']);
    expect(s.push(Buffer.from(':2'))).toEqual([]);
    expect(s.push(Buffer.from('}\0{"id":3}\0'))).toEqual(['{"id":2}', '{"id":3}']);
  });
});

describe('web preview viewport and URLs', () => {
  it('accepts presets and clamps custom sizes', () => {
    expect(normalizeViewport('phone')).toEqual(VIEWPORT_PRESETS.phone);
    expect(normalizeViewport({ preset: 'desktop' })).toEqual(VIEWPORT_PRESETS.desktop);
    expect(normalizeViewport({ width: 100, height: 99999 })).toEqual({ width: 240, height: 2560, dpr: 1, mobile: true });
    expect(normalizeViewport({ width: 1024, height: 768, dpr: 2 })).toEqual({ width: 1024, height: 768, dpr: 2, mobile: false });
    expect(() => normalizeViewport('watch')).toThrow(/Unknown size/);
  });

  it('encodes even frame sizes that fit the quality preset', () => {
    expect(frameSize(VIEWPORT_PRESETS.phone, 'balanced')).toEqual({ width: 592, height: 1280 });
    expect(frameSize(VIEWPORT_PRESETS.laptop, 'balanced')).toEqual({ width: 1280, height: 800 });
    expect(frameSize({ width: 333, height: 241, dpr: 1, mobile: true }, 'sharp')).toEqual({ width: 334, height: 242 });
  });

  it('only allows localhost unless opted in', () => {
    expect(urlAllowed('http://localhost:5173/')).toBe(true);
    expect(urlAllowed('http://127.0.0.1:8000/docs')).toBe(true);
    expect(urlAllowed('http://app.localhost:3000')).toBe(true);
    expect(urlAllowed('https://example.com')).toBe(false);
    expect(urlAllowed('https://example.com', true)).toBe(true);
    expect(urlAllowed('file:///etc/passwd', true)).toBe(false);
    expect(urlAllowed('javascript:alert(1)', true)).toBe(false);
  });

  it('completes URLs typed on the phone', () => {
    expect(normalizeUrl('localhost:3000')).toBe('http://localhost:3000');
    expect(normalizeUrl(':5173/a')).toBe('http://localhost:5173/a');
    expect(normalizeUrl('/settings', 'http://localhost:5173/home')).toBe('http://localhost:5173/settings');
    expect(normalizeUrl('https://localhost:8443')).toBe('https://localhost:8443');
  });
});

describe.skipIf(!ChromeBrowser.available())('Rift Chrome (real browser)', () => {
  const browser = new ChromeBrowser();
  afterAll(() => browser.shutdown());

  it('keeps one page per project and reuses it', async () => {
    const a = await browser.page('/projects/a');
    const b = await browser.page('/projects/b');
    expect(a.targetId).not.toBe(b.targetId);
    expect(await browser.page('/projects/a')).toBe(a);
    await a.setViewport(VIEWPORT_PRESETS.phone);
    // Like a real app: mobile emulation honours <meta name=viewport>.
    const { frameTree } = await a.send('Page.getFrameTree');
    await a.send('Page.setDocumentContent', { frameId: frameTree.frame.id, html: '<meta name="viewport" content="width=device-width,initial-scale=1"><p>hi</p>' });
    const r = await a.send('Runtime.evaluate', { expression: '[innerWidth, innerHeight, navigator.maxTouchPoints]', returnByValue: true });
    expect(r.result.value).toEqual([390, 844, 5]);
    await a.send('Runtime.evaluate', { expression: 'console.error("boom")' });
    await new Promise((r) => setTimeout(r, 100));
    expect(a.console().map((d) => d.text)).toContain('boom');
    const png = await a.screenshot();
    expect(png.subarray(1, 4).toString()).toBe('PNG');
  }, 30_000);
});
