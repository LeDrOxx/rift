import { describe, expect, it } from 'vitest';
import { mkdtempSync, writeFileSync, rmSync, mkdirSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { mediaTypeOf, readRaw } from '../src/fileRaw.js';

describe('raw file reads', () => {
  it('returns base64 bytes with a media type', () => {
    const dir = mkdtempSync(join(tmpdir(), 'rift-raw-'));
    try {
      writeFileSync(join(dir, 'a.PNG'), Buffer.from([0x89, 0x50, 0, 1]));
      const r = readRaw(join(dir, 'a.PNG'));
      expect(r).toMatchObject({ name: 'a.PNG', mediaType: 'image/png', size: 4 });
      expect(Buffer.from(r.data, 'base64')).toEqual(Buffer.from([0x89, 0x50, 0, 1]));
      mkdirSync(join(dir, 'sub'));
      expect(() => readRaw(join(dir, 'sub'))).toThrow(/folder/);
      expect(() => readRaw(join(dir, 'missing.pdf'))).toThrow(/no longer exists/);
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });

  it('guesses common types and leaves unknown ones empty', () => {
    expect(mediaTypeOf('doc.pdf')).toBe('application/pdf');
    expect(mediaTypeOf('x.docx')).toContain('wordprocessingml');
    expect(mediaTypeOf('x.weird')).toBe('');
  });
});
