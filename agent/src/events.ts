import { EventEmitter } from 'node:events';
import type { DatabaseSync } from 'node:sqlite';

export interface RiftEvent {
  seq: number;
  ts: number;
  type: string;
  sessionId?: string;
  project?: string;
  data: unknown;
}

/** Event types that are high-volume or transient and are not stored in the log. */
const EPHEMERAL = new Set(['assistant.delta', 'app.log', 'app.state', 'devices.changed', 'changes.updated', 'quota.state', 'stream.state', 'session.state', 'session.settings', 'session.focus', 'usage.updated', 'ui.navigate', 'settings.changed', 'service.state', 'service.log', 'browser.state', 'actions.changed', 'action.state', 'action.log', 'controls.state']);

/**
 * Every event gets a global, monotonically increasing seq. Durable events are persisted so the
 * phone can replay what it missed (`hello.lastSeq`) and page back through chat history.
 */
export class EventBus extends EventEmitter {
  constructor(private db: DatabaseSync) {
    super();
    this.setMaxListeners(100);
  }

  publish(type: string, data: unknown, scope: { sessionId?: string; project?: string } = {}): RiftEvent {
    const ts = Date.now();
    let seq: number;
    if (EPHEMERAL.has(type)) {
      seq = 0; // transient: never stored or replayed; clients ignore seq 0 when tracking lastSeq
    } else {
      const r = this.db
        .prepare('INSERT INTO events(ts, type, session_id, project, data) VALUES(?, ?, ?, ?, ?)')
        .run(ts, type, scope.sessionId ?? null, scope.project ?? null, JSON.stringify(data));
      seq = Number(r.lastInsertRowid);
    }
    const ev: RiftEvent = { seq, ts, type, sessionId: scope.sessionId, project: scope.project, data };
    this.emit('event', ev);
    return ev;
  }

  lastSeq(): number {
    const row = this.db.prepare('SELECT MAX(seq) AS s FROM events').get() as { s: number | null };
    return row.s ?? 0;
  }

  /** Durable events after `seq`; with `sessions`, only those chats' events. */
  since(seq: number, limit = 1000, sessions?: string[]): RiftEvent[] {
    if (sessions) {
      if (!sessions.length) return [];
      const marks = sessions.map(() => '?').join(', ');
      const own = this.db.prepare(`SELECT * FROM events WHERE seq > ? AND session_id IN (${marks}) ORDER BY seq LIMIT ?`).all(Math.floor(seq), ...sessions, limit) as any[];
      return own.map(toEvent);
    }
    const rows = this.db.prepare('SELECT * FROM events WHERE seq > ? ORDER BY seq LIMIT ?').all(Math.floor(seq), limit) as any[];
    return rows.map(toEvent);
  }

  history(sessionId: string, beforeSeq = Number.MAX_SAFE_INTEGER, limit = 200): RiftEvent[] {
    const rows = this.db
      .prepare('SELECT * FROM events WHERE session_id = ? AND seq < ? ORDER BY seq DESC LIMIT ?')
      .all(sessionId, beforeSeq, limit) as any[];
    return rows.reverse().map(toEvent);
  }
}

function toEvent(r: any): RiftEvent {
  return { seq: r.seq, ts: r.ts, type: r.type, sessionId: r.session_id ?? undefined, project: r.project ?? undefined, data: JSON.parse(r.data) };
}
