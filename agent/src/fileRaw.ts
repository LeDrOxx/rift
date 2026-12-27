import { readFileSync, statSync } from 'node:fs';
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
  rtf: 'application/rtf', zip: 'application/zip', epub: 'application/epub+zip', csv: 'text/csv', txt: 'text/plain',
};

export function mediaTypeOf(name: string): string {
  return TYPES[extname(name).slice(1).toLowerCase()] ?? '';
}

/** A whole file as base64, for previews that need the bytes. [full] is an already-checked path. */
export function readRaw(full: string, label = basename(full)): RawFile {
  let size: number;
  try {
    const st = statSync(full);
    if (st.isDirectory()) throw new RpcError('BAD_PATH', `${label} is a folder, not a file`);
    // Reading a pipe would block the agent.
    if (!st.isFile()) throw new RpcError('BAD_PATH', `${label} isn't a regular file`);
    size = st.size;
  } catch (e: any) {
    if (e instanceof RpcError) throw e;
    if (e?.code === 'ENOENT' || e?.code === 'ENOTDIR') throw new RpcError('NOT_FOUND', `${label} no longer exists`);
    if (e?.code === 'EACCES' || e?.code === 'EPERM') throw new RpcError('FORBIDDEN', `No permission to read ${label}`);
    throw e;
  }
  if (size > MAX_RAW_BYTES) throw new RpcError('TOO_LARGE', `${label} is too big to preview (over ${MAX_RAW_BYTES / 1024 / 1024} MB)`);
  const buf = readFileSync(full);
  return { name: basename(full), mediaType: mediaTypeOf(full), size: buf.length, data: buf.toString('base64') };
}
