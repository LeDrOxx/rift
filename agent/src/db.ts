import { chmodSync, existsSync } from 'node:fs';
import { DatabaseSync } from 'node:sqlite';
import { join } from 'node:path';
import { RIFT_DIR } from './config.js';

/** Single SQLite file for paired devices, projects, sessions and the event log. */
export function openDb(path = join(RIFT_DIR, 'agent.db')): DatabaseSync {
  const db = new DatabaseSync(path);
  // Holds token hashes and chat history: owner-only.
  if (path !== ':memory:') for (const f of [path, `${path}-wal`, `${path}-shm`]) if (existsSync(f)) chmodSync(f, 0o600);
  db.exec(`
    PRAGMA journal_mode = WAL;
    PRAGMA foreign_keys = ON;
    CREATE TABLE IF NOT EXISTS devices (
      id TEXT PRIMARY KEY,
      name TEXT NOT NULL,
      token_hash TEXT NOT NULL UNIQUE,
      created_at INTEGER NOT NULL,
      last_seen INTEGER,
      revoked INTEGER NOT NULL DEFAULT 0
    );
    CREATE TABLE IF NOT EXISTS projects (
      path TEXT PRIMARY KEY,
      last_opened INTEGER NOT NULL,
      last_session_id TEXT
    );
    CREATE TABLE IF NOT EXISTS events (
      seq INTEGER PRIMARY KEY AUTOINCREMENT,
      ts INTEGER NOT NULL,
      type TEXT NOT NULL,
      session_id TEXT,
      project TEXT,
      data TEXT NOT NULL
    );
    CREATE INDEX IF NOT EXISTS events_session ON events(session_id, seq);
    CREATE TABLE IF NOT EXISTS sessions (
      id TEXT PRIMARY KEY,
      project TEXT NOT NULL,
      sdk_session_id TEXT,
      title TEXT,
      created_at INTEGER NOT NULL,
      updated_at INTEGER NOT NULL
    );
    CREATE INDEX IF NOT EXISTS sessions_project ON sessions(project, updated_at);
    CREATE TABLE IF NOT EXISTS kv (k TEXT PRIMARY KEY, v TEXT NOT NULL);
  `);
  // v2: remember whether a Rift session continues a session started at the desk.
  const cols = db.prepare('PRAGMA table_info(sessions)').all() as Array<{ name: string }>;
  if (!cols.some((c) => c.name === 'resumed_from_desk')) db.exec('ALTER TABLE sessions ADD COLUMN resumed_from_desk INTEGER NOT NULL DEFAULT 0');
  // v3: a second, narrower token per phone for its home screen widget.
  const dev = db.prepare('PRAGMA table_info(devices)').all() as Array<{ name: string }>;
  if (!dev.some((c) => c.name === 'widget_token_hash')) db.exec('ALTER TABLE devices ADD COLUMN widget_token_hash TEXT');
  return db;
}

export function kvGet<T>(db: DatabaseSync, k: string): T | undefined {
  const row = db.prepare('SELECT v FROM kv WHERE k = ?').get(k) as { v: string } | undefined;
  return row ? (JSON.parse(row.v) as T) : undefined;
}

export function kvSet(db: DatabaseSync, k: string, v: unknown): void {
  db.prepare('INSERT INTO kv(k, v) VALUES(?, ?) ON CONFLICT(k) DO UPDATE SET v = excluded.v').run(k, JSON.stringify(v));
}
