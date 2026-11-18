import { describe, expect, it } from 'vitest';
import { mkdtempSync, mkdirSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { deflateSync } from 'node:zlib';
import { findIconTheme, IconTheme, Languages, stripJsonComments } from '../src/iconTheme.js';
import { toSfnt } from '../src/fileIcons.js';

function fixture() {
  const root = mkdtempSync(join(tmpdir(), 'rift-icons-'));
  const ext = join(root, 'theme-ext');
  mkdirSync(join(ext, 'icons'), { recursive: true });
  writeFileSync(join(ext, 'icons', 'dart.svg'), '<svg/>');
  writeFileSync(join(ext, 'icons', 'f.woff'), 'x');
  writeFileSync(join(ext, 'theme.json'), `{
    // comments and trailing commas, like Seti
    "fonts": [{ "id": "glyphs", "src": [{ "path": "./icons/f.woff", "format": "woff" }], "size": "150%" }],
    "iconDefinitions": {
      "_dart": { "iconPath": "./icons/dart.svg" },
      "_ts": { "fontCharacter": "\\\\E099", "fontColor": "#519aba" },
      "_test": { "fontCharacter": "\\\\E100" },
      "_json": { "fontCharacter": "\\\\E055" },
      "_file": { "fontCharacter": "\\\\E023" },
      "_folder": { "fontCharacter": "\\\\E024" },
    },
    "file": "_file", "folder": "_folder",
    "fileExtensions": { "dart": "_dart", "test.ts": "_test" },
    "fileNames": { "Package.json": "_json" },
    "languageIds": { "typescript": "_ts" },
    "light": { "fileExtensions": { "dart": "_file" } },
  }`);
  const exts = [
    { extensionPath: ext, packageJSON: { contributes: { iconThemes: [{ id: 'my-theme', path: './theme.json' }] } } },
    { extensionPath: join(root, 'ts'), packageJSON: { contributes: { languages: [{ id: 'typescript', extensions: ['.ts'] }] } } },
  ];
  return { exts, langs: new Languages(exts) };
}

describe('icon themes', () => {
  it('resolves names the way VS Code does', async () => {
    const { exts, langs } = fixture();
    const path = findIconTheme(exts, 'my-theme')!;
    expect(findIconTheme(exts, 'other')).toBeUndefined();
    const t = await IconTheme.load(path);
    expect(await t.icon('main.dart', false, langs)).toEqual({ kind: 'img', src: `data:image/svg+xml;base64,${Buffer.from('<svg/>').toString('base64')}` });
    expect(await t.icon('a.ts', false, langs)).toEqual({ kind: 'font', font: 'glyphs', char: '', color: '#519aba', size: undefined }); // by language
    expect((await t.icon('a.test.ts', false, langs))).toMatchObject({ char: '' }); // longest extension first
    expect((await t.icon('package.json', false, langs))).toMatchObject({ char: '' }); // file names are case-insensitive
    expect((await t.icon('x.zzz', false, langs))).toMatchObject({ char: '' });
    expect((await t.icon('src', true, langs))).toMatchObject({ char: '' });
    expect(t.fonts.map((f) => [f.id, f.size])).toEqual([['glyphs', '150%']]);
    const light = await IconTheme.load(path, 'light');
    expect(await light.icon('main.dart', false, langs)).toMatchObject({ char: '' });
  });

  it('strips comments but not strings', () => {
    expect(JSON.parse(stripJsonComments('{"a": "http://x//y", /* c */ "b": [1,],}'))).toEqual({ a: 'http://x//y', b: [1] });
  });

  it('unpacks WOFF to sfnt', () => {
    const table = Buffer.from('hello table data '.repeat(8));
    const comp = deflateSync(table);
    const woff = Buffer.alloc(44 + 20 + comp.length);
    woff.write('wOFF', 0, 'latin1');
    woff.writeUInt32BE(0x00010000, 4);
    woff.writeUInt16BE(1, 12);
    woff.write('cmap', 44, 'latin1');
    woff.writeUInt32BE(64, 48);
    woff.writeUInt32BE(comp.length, 52);
    woff.writeUInt32BE(table.length, 56);
    comp.copy(woff, 64);
    const out = toSfnt(woff)!;
    expect(out.readUInt32BE(0)).toBe(0x00010000);
    expect(out.toString('latin1', 12, 16)).toBe('cmap');
    expect(out.subarray(28, 28 + table.length).equals(table)).toBe(true);
    expect(toSfnt(Buffer.from('wOF2xxxxxxxxxxxx'))).toBeNull();
  });
});
