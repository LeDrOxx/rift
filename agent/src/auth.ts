import { createHash, randomBytes, randomUUID, timingSafeEqual } from 'node:crypto';
import type { DatabaseSync } from 'node:sqlite';

const PAIR_CODE_TTL_MS = 5 * 60_000;

function sha256(s: string): string {
  return createHash('sha256').update(s).digest('hex');
}

export interface PairedDevice {
  id: string;
  name: string;
  created_at: number;
  last_seen: number | null;
  revoked: number;
}

/**
 * Pairing codes are single-use and expire after 5 minutes. Device tokens are random 256-bit
 * values; only their SHA-256 hash is stored on the Mac.
 */
export class Auth {
  private codes = new Map<string, number>(); // code -> expiry

  constructor(private db: DatabaseSync) {}

  newPairCode(now = Date.now()): string {
    for (const [c, exp] of this.codes) if (exp < now) this.codes.delete(c);
    const code = randomBytes(16).toString('base64url');
    this.codes.set(code, now + PAIR_CODE_TTL_MS);
    return code;
  }

  /** Consumes the code (even on failure of later steps) and issues a device token. */
  claim(code: string, deviceName: string, now = Date.now()): { deviceId: string; token: string } | null {
    const exp = this.codes.get(code);
    this.codes.delete(code);
    if (!exp || exp < now) return null;
    const token = randomBytes(32).toString('base64url');
    const deviceId = randomUUID();
    this.db
      .prepare('INSERT INTO devices(id, name, token_hash, created_at) VALUES(?, ?, ?, ?)')
      .run(deviceId, deviceName.slice(0, 80) || 'iPhone', sha256(token), now);
    return { deviceId, token };
  }

  verify(token: unknown): PairedDevice | null {
    if (typeof token !== 'string' || token.length < 20 || token.length > 200) return null;
    const hash = sha256(token);
    const row = this.db.prepare('SELECT * FROM devices WHERE token_hash = ? AND revoked = 0').get(hash) as
      | (PairedDevice & { token_hash: string })
      | undefined;
    if (!row) return null;
    // Constant-time compare for defence in depth (lookup was by hash already).
    if (!timingSafeEqual(Buffer.from(row.token_hash), Buffer.from(hash))) return null;
    this.db.prepare('UPDATE devices SET last_seen = ? WHERE id = ?').run(Date.now(), row.id);
    return { id: row.id, name: row.name, created_at: row.created_at, last_seen: row.last_seen, revoked: row.revoked };
  }

  /**
   * A token for the phone's home screen widget, replacing its earlier one. It is only accepted by
   * `POST /actions/run` (never by `hello`), and stops working when the phone is revoked.
   */
  issueWidgetToken(deviceId: string): string {
    const token = randomBytes(32).toString('base64url');
    this.db.prepare('UPDATE devices SET widget_token_hash = ? WHERE id = ?').run(sha256(token), deviceId);
    return token;
  }

  verifyWidget(token: unknown): { id: string } | null {
    if (typeof token !== 'string' || token.length < 20 || token.length > 200) return null;
    const row = this.db.prepare('SELECT id FROM devices WHERE widget_token_hash = ? AND revoked = 0').get(sha256(token)) as { id: string } | undefined;
    return row ? { id: row.id } : null;
  }

  list(): PairedDevice[] {
    return this.db.prepare('SELECT id, name, created_at, last_seen, revoked FROM devices ORDER BY created_at').all() as unknown as PairedDevice[];
  }

  revoke(idOrPrefix: string): number {
    const r = this.db.prepare('UPDATE devices SET revoked = 1 WHERE id LIKE ?').run(idOrPrefix + '%');
    return Number(r.changes);
  }
}
