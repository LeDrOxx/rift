import { describe, expect, it } from 'vitest';
import { execFileSync } from 'node:child_process';
import { mkdtempSync, mkdirSync, realpathSync, symlinkSync, writeFileSync, rmSync } from 'node:fs';
import { homedir, tmpdir } from 'node:os';
import { join } from 'node:path';
import { readRaw } from '../src/fileRaw.js';
import { browseHost, readHostFile, assertHostPath, assertReadablePath, isNetworkPath } from '../src/hostFiles.js';
import { homeDir } from '../src/paths.js';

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
