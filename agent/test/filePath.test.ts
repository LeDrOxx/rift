import { describe, expect, it } from 'vitest';
import { imagePath, outsidePath, parseFileRef } from '../../shared/filePath.js';

describe('files named in a chat', () => {
  it('tells project files from files elsewhere', () => {
    expect(outsidePath('lib/a.ts', '/u/me/app', '/u/me')).toBeUndefined();
    expect(outsidePath('/u/me/app/lib/a.ts', '/u/me/app', '/u/me')).toBeUndefined();
    expect(outsidePath('c:\\src\\App\\a.ts', 'C:\\src\\app')).toBeUndefined();
    expect(outsidePath('/tmp/shot.png', '/u/me/app', '/u/me')).toBe('/tmp/shot.png');
    expect(outsidePath('/u/me/app2/a.ts', '/u/me/app', '/u/me')).toBe('/u/me/app2/a.ts');
    expect(outsidePath('~/app/a.ts', '/u/me/app', '/u/me')).toBe('/u/me/app/a.ts');
    expect(outsidePath('C:\\Temp\\shot.png', 'C:\\src\\app')).toBe('C:\\Temp\\shot.png');
  });

  it('reads everything from the computer in a free chat', () => {
    expect(outsidePath('notes.md', '/u/me', '/u/me')).toBe('/u/me/notes.md');
    expect(outsidePath('/tmp/shot.png', '/u/me', '/u/me')).toBe('/tmp/shot.png');
  });

  it('reads image targets and line numbers', () => {
    expect(imagePath('/tmp/my%20shot.png')).toBe('/tmp/my shot.png');
    expect(imagePath('file:///C:/Temp/x.png')).toBe('C:/Temp/x.png');
    expect(imagePath('/tmp/100%.png')).toBe('/tmp/100%.png');
    expect(parseFileRef('./a/b.ts:12-20')).toEqual({ path: 'a/b.ts', line: 12 });
    expect(parseFileRef('b.ts#L7')).toEqual({ path: 'b.ts', line: 7 });
    expect(parseFileRef('/tmp/shot.png')).toEqual({ path: '/tmp/shot.png', line: 0 });
  });
});
