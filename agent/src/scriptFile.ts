import { constants } from 'node:fs';
import { open } from 'node:fs/promises';
import { basename, extname, isAbsolute, win32 } from 'node:path';
import type { ControlCommand } from './controls.js';
import { IS_MAC } from './proc.js';
import { RpcError } from './rpcError.js';

/** How much of a script file the apps show. */
const PREVIEW_BYTES = 64 * 1024;

export interface ScriptFile {
  path: string;
  content: string;
  truncated: boolean;
}

/** A full path to a script file. Whether it exists is checked when it's read. */
export function normalizeScriptPath(p: string): string {
  if (p.length > 1000 || /[\x00-\x1f]/.test(p) || !(isAbsolute(p) || win32.isAbsolute(p))) throw new RpcError('BAD_ACTION', 'Pick a script file');
  return p;
}

/**
 * Reads the start of the user's own script file. Asynchronous on purpose: for a file in Desktop,
 * Documents or Downloads, macOS holds the first read until the user has answered its question.
 */
export async function readScriptFile(path: string): Promise<ScriptFile> {
  const name = basename(path);
  try {
    // O_NONBLOCK: opening a pipe would otherwise wait for a writer. It's refused just below.
    const f = await open(path, constants.O_RDONLY | (constants.O_NONBLOCK ?? 0));
    try {
      const st = await f.stat();
      if (!st.isFile()) throw new RpcError('BAD_ACTION', `${name} is a folder or something else that can't run. Pick a script file`);
      const { bytesRead, buffer } = await f.read(Buffer.alloc(Math.min(st.size, PREVIEW_BYTES)), 0, Math.min(st.size, PREVIEW_BYTES), 0);
      const data = buffer.subarray(0, bytesRead);
      if (data.includes(0)) throw new RpcError('BAD_ACTION', `${name} is a program, not a script`);
      return { path, content: data.toString('utf8').replace(/^\ufeff/, ''), truncated: st.size > bytesRead };
    } finally {
      await f.close();
    }
  } catch (e) {
    const code = (e as NodeJS.ErrnoException).code;
    if (code === 'ENOENT' || code === 'ENOTDIR') throw new RpcError('BAD_PATH', `${name} was moved or deleted. Pick it again in Rift Desktop`);
    if (code === 'EISDIR') throw new RpcError('BAD_ACTION', `${name} is a folder. Pick a script file`);
    if (code === 'EPERM' || code === 'EACCES') throw new RpcError('BAD_PATH', `Rift isn't allowed to read ${name}.${IS_MAC ? ' Allow Rift Agent in System Settings > Privacy & Security > Files & Folders' : ''}`);
    throw e;
  }
}

const BY_EXTENSION: Record<string, string> = { '.sh': 'bash', '.bash': 'bash', '.py': 'python3', '.js': 'node', '.mjs': 'node', '.cjs': 'node', '.rb': 'ruby', '.applescript': 'osascript' };

/** Fixed: the program and its arguments follow as "$@", so no path ends up inside a command string. */
const EXEC = 'exec "$@"';

/**
 * The argv that runs the user's own script file, through a login shell so it finds the same tools as
 * in a terminal. Its `#!` line decides what runs it (it needn't be marked executable), then its
 * extension, then the login shell. Undefined on Windows for a type PowerShell should start itself.
 */
export function fileCommand(platform: NodeJS.Platform, file: string, content: string): ControlCommand | undefined {
  const ext = extname(file).toLowerCase();
  if (platform === 'win32') {
    if (['.ps1', '.bat', '.cmd'].includes(ext)) return undefined;
    const program = { '.py': 'python', '.js': 'node', '.mjs': 'node', '.cjs': 'node' }[ext];
    if (!program) throw new RpcError('BAD_ACTION', 'Rift can run .ps1, .bat, .cmd, .py and .js files');
    return { file: program, args: [file] };
  }
  const shell = platform === 'darwin' ? '/bin/zsh' : '/bin/bash';
  const bang = /^#!\s*(\S+)[ \t]*(.*)/.exec(content);
  // macOS splits the rest of the line into arguments; Linux passes it as one.
  const rest = bang?.[2]?.trim();
  const program = bang ? [bang[1]!, ...(rest ? (platform === 'darwin' ? rest.split(/\s+/) : [rest]) : [])] : [BY_EXTENSION[ext] ?? shell];
  return { file: shell, args: ['-l', '-c', EXEC, 'rift', ...program, file] };
}
