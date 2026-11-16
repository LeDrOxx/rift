import { describe, expect, it } from 'vitest';
import { mkdtempSync, mkdirSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import path, { join } from 'node:path';
import { isWithin } from '../src/paths.js';
import { resolveCmd } from '../src/proc.js';
import { adminEndpoint } from '../src/config.js';

describe('isWithin', () => {
  it('compares Windows paths case-insensitively', () => {
    expect(isWithin('C:\\Users\\Ami\\proj', 'c:\\users\\ami\\Proj\\src\\a.ts', path.win32)).toBe(true);
    expect(isWithin('C:\\Users\\Ami\\proj', 'C:\\Users\\Ami\\proj', path.win32)).toBe(true);
    expect(isWithin('C:\\Users\\Ami\\proj', 'C:\\Users\\Ami\\project2', path.win32)).toBe(false);
    expect(isWithin('C:\\Users\\Ami\\proj', 'C:\\Users\\Ami\\proj\\..\\secret', path.win32)).toBe(false);
    expect(isWithin('C:\\Users\\Ami\\proj', 'D:\\Users\\Ami\\proj', path.win32)).toBe(false);
  });
  it('stays case-sensitive on POSIX', () => {
    expect(isWithin('/a/proj', '/a/proj/x', path.posix)).toBe(true);
    expect(isWithin('/a/proj', '/a/Proj/x', path.posix)).toBe(false);
    expect(isWithin('/a/proj', '/a/proj2', path.posix)).toBe(false);
  });
});

describe('resolveCmd (Windows launchers)', () => {
  const dir = mkdtempSync(join(tmpdir(), 'rift-win-'));
  writeFileSync(join(dir, 'flutter.bat'), '');
  writeFileSync(join(dir, 'adb.exe'), '');
  mkdirSync(join(dir, 'node_modules', 'npm', 'bin'), { recursive: true });
  writeFileSync(join(dir, 'npx.cmd'), '');
  writeFileSync(join(dir, 'node_modules', 'npm', 'bin', 'npx-cli.js'), '');
  const env = { PATH: dir, PATHEXT: '.EXE;.BAT;.CMD', ComSpec: 'cmd.exe' };

  it('is the identity off Windows', () => {
    expect(resolveCmd('flutter', ['run'], env, false)).toEqual({ file: 'flutter', args: ['run'], verbatim: false });
  });
  it('runs .exe files directly', () => {
    expect(resolveCmd('adb', ['devices'], env, true)).toEqual({ file: join(dir, 'adb.exe'), args: ['devices'], verbatim: false });
  });
  it('wraps .bat in cmd.exe with quoting', () => {
    const r = resolveCmd('flutter', ['run', '-d', 'emulator-5554', '--target', 'lib/my app.dart'], env, true);
    expect(r.file).toBe('cmd.exe');
    expect(r.verbatim).toBe(true);
    expect(r.args.slice(0, 3)).toEqual(['/d', '/s', '/c']);
    expect(r.args[3]).toBe(`"${join(dir, 'flutter.bat')} run -d emulator-5554 --target "lib/my app.dart""`);
  });
  it('refuses arguments cmd.exe would interpret', () => {
    for (const bad of ['a&calc', 'x|y', '%PATH%', 'a"b', 'a^b', '<in', 'out>', 'a!b', 'a\nb']) {
      expect(() => resolveCmd('flutter', ['run', bad], env, true)).toThrow(/Refusing/);
    }
  });
  it('runs npx through node instead of the .cmd shim', () => {
    const r = resolveCmd('npx', ['expo', 'start'], env, true);
    expect(r).toEqual({ file: process.execPath, args: [join(dir, 'node_modules', 'npm', 'bin', 'npx-cli.js'), 'expo', 'start'], verbatim: false });
  });
});

describe('adminEndpoint', () => {
  it('uses a per-user named pipe on Windows and a socket elsewhere', () => {
    expect(adminEndpoint('win32')).toMatch(/^\\\\\.\\pipe\\rift-admin-[A-Za-z0-9_.-]+$/);
    expect(adminEndpoint('darwin', '/tmp/r')).toBe('/tmp/r/admin.sock');
  });
});

describe('addAllowedRoot', async () => {
  const { addAllowedRoot, isSafeRoot } = await import('../src/config.js');
  const { homedir } = await import('node:os');
  it('refuses home, filesystem roots and missing folders; adds new folders once', () => {
    expect(isSafeRoot(homedir())).toBe(false);
    expect(isSafeRoot('/')).toBe(false);
    const cfg: any = { allowedRoots: [] };
    const dir = mkdtempSync(join(tmpdir(), 'rift-root-'));
    expect(addAllowedRoot(cfg, 'relative/path')).toBe(false);
    expect(addAllowedRoot(cfg, join(dir, 'missing'))).toBe(false);
    expect(addAllowedRoot(cfg, dir)).toBe(true);
    mkdirSync(join(dir, 'sub'));
    expect(addAllowedRoot(cfg, join(dir, 'sub'))).toBe(false);
    expect(cfg.allowedRoots).toHaveLength(1);
  });
});
