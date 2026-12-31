import { describe, expect, it, vi } from 'vitest';
import { execFileSync } from 'node:child_process';
import { mkdtempSync, mkdirSync, realpathSync, symlinkSync, writeFileSync, rmSync } from 'node:fs';
import { homedir, tmpdir } from 'node:os';
import { join } from 'node:path';
import { readRaw } from '../src/fileRaw.js';
import { browseHost, makeFolder, readHostFile, assertHostPath, assertReadablePath, isNetworkPath } from '../src/hostFiles.js';
import { openDb } from '../src/db.js';
import { homeDir } from '../src/paths.js';
import { Projects } from '../src/projects.js';

it('tells network shares from local paths', () => {
  for (const p of ['\\\\server\\share\\x.png', '//server/share/x.png']) expect(isNetworkPath(p)).toBe(true);
  for (const p of ['C:\\Temp\\x.png', '/tmp/x.png']) expect(isNetworkPath(p)).toBe(false);
});

describe.skipIf(process.platform === 'win32')('host file browser', () => {
  it('starts at the home folder with no way up', () => {
    const l = browseHost();
    expect(l.path).toBe(homeDir());
    expect(l.parent).toBeUndefined();
  });

  it('lists folders first, hides dotfiles unless asked, and reads text', () => {
    const dir = mkdtempSync(join(homedir(), '.rift-hostfiles-test-'));
    try {
      mkdirSync(join(dir, 'b'));
      writeFileSync(join(dir, 'a.txt'), 'hello');
      writeFileSync(join(dir, '.secret'), 'x');
      const l = browseHost(dir);
      expect(l.entries.map((e) => e.name)).toEqual(['b', 'a.txt']);
      expect(browseHost(dir, true).entries.some((e) => e.name === '.secret')).toBe(true);
      expect(readHostFile(join(dir, 'a.txt'))).toMatchObject({ content: 'hello', binary: false });
      writeFileSync(join(dir, 'bin'), Buffer.from([1, 0, 2]));
      expect(readHostFile(join(dir, 'bin')).binary).toBe(true);
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });

  it('for picking a folder: folders only, with their kind', () => {
    const dir = mkdtempSync(join(homedir(), '.rift-hostfiles-test-'));
    try {
      mkdirSync(join(dir, 'app'));
      mkdirSync(join(dir, 'notes'));
      writeFileSync(join(dir, 'a.txt'), 'x');
      const kindOf = (d: string) => (d.endsWith('app') ? 'flutter' : null);
      expect(browseHost(dir, false, kindOf).entries.map((e) => [e.name, e.kind])).toEqual([['app', 'flutter'], ['notes', undefined]]);
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
    // macOS would ask for permission.
    const looked: string[] = [];
    browseHost(undefined, false, (d) => (looked.push(d), null));
    expect(looked).not.toContain(join(homeDir(), 'Documents'));
  });

  it('makes a folder, with a sensible name only', () => {
    const dir = realpathSync(mkdtempSync(join(homedir(), '.rift-hostfiles-test-')));
    try {
      expect(makeFolder(dir, ' my shop ')).toBe(join(dir, 'my shop'));
      expect(browseHost(dir).entries.map((e) => [e.name, e.dir])).toEqual([['my shop', true]]);
      expect(() => makeFolder(dir, 'my shop')).toThrow(/already exists/);
      for (const bad of ['', '  ', '.', '..', 'a/b', '../x', 'a\\b', 'a:b', 'a\0b', 'x.', 'x'.repeat(256), undefined, 5]) expect(() => makeFolder(dir, bad), String(bad)).toThrow();
      expect(() => makeFolder(join(dir, 'gone'), 'x')).toThrow(/no longer exists/);
      expect(browseHost(dir).entries).toHaveLength(1);
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });

  it('a picked folder becomes allowed; a clone allows only itself', async () => {
    const dir = realpathSync(mkdtempSync(join(homedir(), '.rift-hostfiles-test-')));
    try {
      const src = join(dir, 'src.git');
      execFileSync('git', ['init', '-q', '--bare', src]);
      mkdirSync(join(dir, 'picked'));
      mkdirSync(join(dir, 'into'));
      const cfg: any = { allowedRoots: [] };
      let saved = 0;
      const p = new Projects(openDb(':memory:'), cfg, () => saved++);
      expect(() => p.open(join(dir, 'picked'))).toThrow(/Outside allowed/);
      expect(p.allow(join(dir, 'picked'))).toBe(join(dir, 'picked'));
      p.allow(join(dir, 'picked'));
      expect([p.open(join(dir, 'picked')).name, saved]).toEqual(['picked', 1]);
      expect(() => p.allow(homedir())).toThrow(/not the top level/);
      expect(() => p.allow('/etc')).toThrow(/home folder/);

      vi.stubEnv('GIT_CONFIG_COUNT', '1');
      vi.stubEnv('GIT_CONFIG_KEY_0', `url.${dir}/.insteadOf`);
      vi.stubEnv('GIT_CONFIG_VALUE_0', 'https://example.test/');
      expect((await p.clone(join(dir, 'into'), 'https://example.test/src.git')).path).toBe(join(dir, 'into', 'src'));
      expect([p.isAllowed(join(dir, 'into', 'src')), p.isAllowed(join(dir, 'into'))]).toEqual([true, false]);
      await expect(p.clone('/etc', 'https://example.test/src.git')).rejects.toThrow(/home folder/);
    } finally {
      vi.unstubAllEnvs();
      rmSync(dir, { recursive: true, force: true });
    }
  });

  it('refuses paths outside the home folder', () => {
    expect(() => assertHostPath('/etc')).toThrow();
    expect(() => assertHostPath(tmpdir().startsWith(homedir()) ? '/' : tmpdir())).toThrow();
    expect(() => assertHostPath('relative/path')).toThrow();
  });

  it.each([...new Set([tmpdir(), '/tmp'])])('reads files in %s, but not what they link to outside', (root) => {
    const dir = mkdtempSync(join(root, 'rift-temp-test-'));
    try {
      const file = join(dir, 'shot.png');
      writeFileSync(file, 'png');
      expect(assertReadablePath(file)).toBe(realpathSync(file));
      expect(readHostFile(file).content).toBe('png');
      symlinkSync('/etc/hosts', join(dir, 'link'));
      expect(() => assertReadablePath(join(dir, 'link'))).toThrow(/temporary folder/);
      expect(() => assertReadablePath('/etc/hosts')).toThrow(/temporary folder/);
      expect(() => assertReadablePath(join(dir, 'gone.png'))).toThrow(/no longer exists/);
      execFileSync('mkfifo', [join(dir, 'pipe')]);
      expect(() => readHostFile(join(dir, 'pipe'))).toThrow(/regular file/);
      expect(() => readRaw(join(dir, 'pipe'))).toThrow(/regular file/);
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });
});
