import { expect, it } from 'vitest';
import { randomBytes } from 'node:crypto';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { MAX_CHUNK_BYTES, readChunk } from '../src/fileRaw.js';

it('sends a file of any size in pieces', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'rift-chunk-test-'));
  try {
    const file = join(dir, 'app.apk');
    const bytes = randomBytes(MAX_CHUNK_BYTES * 2 + 123);
    writeFileSync(file, bytes);
    const got: Buffer[] = [];
    for (let at = 0; at < bytes.length; ) {
      const c = await readChunk(file, at, 50 * MAX_CHUNK_BYTES);
      expect(c).toMatchObject({ name: 'app.apk', size: bytes.length, mediaType: 'application/vnd.android.package-archive' });
      got.push(Buffer.from(c.data, 'base64'));
      at += got.at(-1)!.length;
    }
    expect(got.map((b) => b.length)).toEqual([MAX_CHUNK_BYTES, MAX_CHUNK_BYTES, 123]);
    expect(Buffer.concat(got).equals(bytes)).toBe(true);
    expect((await readChunk(file, bytes.length, undefined)).data).toBe('');
    expect(Buffer.from((await readChunk(file, 5, 10)).data, 'base64').equals(bytes.subarray(5, 15))).toBe(true);
    for (const bad of [-1, 1.5, '0', undefined]) await expect(readChunk(file, bad, 10)).rejects.toThrow(/offset/);
    await expect(readChunk(dir, 0, 10)).rejects.toThrow(/folder/);
    await expect(readChunk(join(dir, 'gone'), 0, 10)).rejects.toThrow(/no longer exists/);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
