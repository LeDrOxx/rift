import { readFileSync, statSync } from 'node:fs';
import { open } from 'node:fs/promises';
import { basename, extname } from 'node:path';
import { RpcError } from './rpcError.js';

/** Biggest file sent whole to the phone for a preview (images, PDFs, media…). */
export const MAX_RAW_BYTES = 25 * 1024 * 1024;

export interface RawFile {
  name: string;
  /** Best guess from the extension; '' when unknown. */
  mediaType: string;
  size: number;
  /** base64 */
  data: string;
}

const TYPES: Record<string, string> = {
  png: 'image/png', jpg: 'image/jpeg', jpeg: 'image/jpeg', gif: 'image/gif', webp: 'image/webp', bmp: 'image/bmp',
  ico: 'image/x-icon', heic: 'image/heic', heif: 'image/heif', tif: 'image/tiff', tiff: 'image/tiff', svg: 'image/svg+xml',
  pdf: 'application/pdf', html: 'text/html', htm: 'text/html',
  mp3: 'audio/mpeg', m4a: 'audio/mp4', wav: 'audio/wav', aac: 'audio/aac', ogg: 'audio/ogg', flac: 'audio/flac',
  mp4: 'video/mp4', m4v: 'video/mp4', mov: 'video/quicktime', webm: 'video/webm',
  doc: 'application/msword', docx: 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  xls: 'application/vnd.ms-excel', xlsx: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  ppt: 'application/vnd.ms-powerpoint', pptx: 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
  pages: 'application/vnd.apple.pages', numbers: 'application/vnd.apple.numbers', key: 'application/vnd.apple.keynote',
  apk: 'application/vnd.android.package-archive', rtf: 'application/rtf', zip: 'application/zip', epub: 'application/epub+zip', csv: 'text/csv', txt: 'text/plain',
};

export function mediaTypeOf(name: string): string {
  return TYPES[extname(name).slice(1).toLowerCase()] ?? '';
}

/** Most bytes sent in one piece of a download. */
export const MAX_CHUNK_BYTES = 1024 * 1024;

export interface FileChunk extends RawFile {
  /** When the file last changed: if it moves, the pieces no longer belong together. */
  modified: number;
}

/** Checks that it's a file that can be read, and returns its size and age. */
function statFile(full: string, label: string): { size: number; modified: number } {
  try {
    const st = statSync(full);
    if (st.isDirectory()) throw new RpcError('BAD_PATH', `${label} is a folder, not a file`);
    // Reading a pipe would block the agent.
    if (!st.isFile()) throw new RpcError('BAD_PATH', `${label} isn't a regular file`);
    return { size: st.size, modified: Math.round(st.mtimeMs) };
  } catch (e: any) {
    if (e instanceof RpcError) throw e;
    if (e?.code === 'ENOENT' || e?.code === 'ENOTDIR') throw new RpcError('NOT_FOUND', `${label} no longer exists`);
    if (e?.code === 'EACCES' || e?.code === 'EPERM') throw new RpcError('FORBIDDEN', `No permission to read ${label}`);
    throw e;
  }
}

/** One piece of a file of any size, for downloads. [full] is an already-checked path. */
export async function readChunk(full: string, offset: unknown, length: unknown, label = basename(full)): Promise<FileChunk> {
  if (!Number.isSafeInteger(offset) || (offset as number) < 0) throw new RpcError('BAD_PARAMS', 'Bad offset');
  const { size, modified } = statFile(full, label);
  const max = Number.isSafeInteger(length) && (length as number) > 0 ? Math.min(length as number, MAX_CHUNK_BYTES) : MAX_CHUNK_BYTES;
  const buf = Buffer.alloc(Math.max(0, Math.min(max, size - (offset as number))));
  let n = 0;
  if (buf.length) {
    try {
      const file = await open(full, 'r');
      try {
        while (n < buf.length) {
          const { bytesRead } = await file.read(buf, n, buf.length - n, (offset as number) + n);
          if (!bytesRead) break;
          n += bytesRead;
        }
      } finally {
        await file.close();
      }
    } catch (e: any) {
      if (e?.code === 'EACCES' || e?.code === 'EPERM') throw new RpcError('FORBIDDEN', `No permission to read ${label}`);
      throw e;
    }
  }
  return { name: basename(full), mediaType: mediaTypeOf(full), size, modified, data: buf.toString('base64', 0, n) };
}

/** A whole file as base64, for previews that need the bytes. [full] is an already-checked path. */
export function readRaw(full: string, label = basename(full)): RawFile {
  const { size } = statFile(full, label);
  if (size > MAX_RAW_BYTES) throw new RpcError('TOO_LARGE', `${label} is too big to preview (over ${MAX_RAW_BYTES / 1024 / 1024} MB)`);
  const buf = readFileSync(full);
  return { name: basename(full), mediaType: mediaTypeOf(full), size: buf.length, data: buf.toString('base64') };
}
