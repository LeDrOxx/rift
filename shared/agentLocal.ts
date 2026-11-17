/**
 * Talking to the Rift agent on this computer, shared by the desktop app and the VS Code extension
 * (esbuild bundles it into both). Only the owner-only admin socket / named pipe and the loopback
 * `/healthz` are used: nothing listens on another interface.
 */
import { readFileSync } from 'node:fs';
import { request } from 'node:http';
import { homedir, userInfo } from 'node:os';
import { join } from 'node:path';

export const RIFT_DIR = process.env.RIFT_HOME ?? join(homedir(), '.rift');

export const NOT_RUNNING = 'The Rift agent is not running on this computer.';

export interface Health {
  ok: boolean;
  version?: string;
}

export function agentPort(): number {
  try {
    return JSON.parse(readFileSync(join(RIFT_DIR, 'config.json'), 'utf8')).port ?? 7878;
  } catch {
    return 7878;
  }
}

/** Same as the agent's adminEndpoint(): a per-user named pipe on Windows, an owner-only socket elsewhere. */
export function adminEndpoint(): string {
  if (process.platform === 'win32') {
    let user = process.env.USERNAME ?? 'user';
    try {
      user = userInfo().username;
    } catch {
      /* keep env */
    }
    return `\\\\.\\pipe\\rift-admin-${user.replace(/[^A-Za-z0-9_.-]/g, '_')}`;
  }
  return join(RIFT_DIR, 'admin.sock');
}

/** POSTs to the local agent's admin channel. `timeoutMs` 0 waits as long as the agent takes. */
export function adminRequest<T = any>(path: string, body: unknown = {}, timeoutMs = 30_000): Promise<T> {
  return new Promise((resolve, reject) => {
    const req = request({ socketPath: adminEndpoint(), path, method: 'POST', headers: { 'content-type': 'application/json' } }, (res) => {
      let b = '';
      res.on('data', (c) => (b += c));
      res.on('end', () => {
        try {
          const data = JSON.parse(b || '{}');
          if (res.statusCode !== 200) reject(new Error(data.error ?? `HTTP ${res.statusCode}`));
          else resolve(data);
        } catch (e) {
          reject(e);
        }
      });
    });
    if (timeoutMs) req.setTimeout(timeoutMs, () => req.destroy(new Error(`The Rift agent did not answer ${path} in time`)));
    req.on('error', (e: NodeJS.ErrnoException) => reject(e.code === 'ENOENT' || e.code === 'ECONNREFUSED' ? new Error(NOT_RUNNING) : e));
    req.end(JSON.stringify(body));
  });
}

export async function health(): Promise<Health> {
  try {
    const r = await fetch(`http://127.0.0.1:${agentPort()}/healthz`, { signal: AbortSignal.timeout(2500) });
    return (await r.json()) as Health;
  } catch {
    return { ok: false };
  }
}
