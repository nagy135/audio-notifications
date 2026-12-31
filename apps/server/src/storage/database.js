import { DatabaseSync } from 'node:sqlite';

const RETENTION_MS = 7 * 86_400_000;

function addColumn(db, table, name, type) {
  const columns = db.prepare(`PRAGMA table_info(${table})`).all();
  if (!columns.some((column) => column.name === name)) {
    db.exec(`ALTER TABLE ${table} ADD COLUMN ${name} ${type}`);
  }
}

export function openDatabase(path) {
  const db = new DatabaseSync(path);
  db.exec(`
    PRAGMA journal_mode=WAL;
    PRAGMA foreign_keys=ON;

    CREATE TABLE IF NOT EXISTS devices (
      id TEXT PRIMARY KEY,
      name TEXT NOT NULL,
      token_hash TEXT UNIQUE NOT NULL,
      created_at INTEGER NOT NULL
    );
    CREATE TABLE IF NOT EXISTS mac_listeners (
      device_id TEXT PRIMARY KEY REFERENCES devices(id) ON DELETE CASCADE
    );
    CREATE TABLE IF NOT EXISTS pairing (
      code_hash TEXT PRIMARY KEY,
      expires_at INTEGER NOT NULL
    );
    CREATE TABLE IF NOT EXISTS messages (
      id TEXT PRIMARY KEY,
      text TEXT NOT NULL,
      created_at INTEGER NOT NULL,
      expires_at INTEGER NOT NULL,
      idempotency_key TEXT UNIQUE,
      payload_hash TEXT NOT NULL
    );
    CREATE TABLE IF NOT EXISTS message_threads (
      message_id TEXT PRIMARY KEY REFERENCES messages(id) ON DELETE CASCADE,
      thread_id TEXT NOT NULL,
      thread_title TEXT NOT NULL,
      environment_id TEXT
    );
    CREATE TABLE IF NOT EXISTS message_projects (
      message_id TEXT PRIMARY KEY REFERENCES messages(id) ON DELETE CASCADE,
      project_id TEXT,
      project_name TEXT NOT NULL
    );
    CREATE TABLE IF NOT EXISTS deliveries (
      message_id TEXT REFERENCES messages(id) ON DELETE CASCADE,
      device_id TEXT REFERENCES devices(id) ON DELETE CASCADE,
      status TEXT NOT NULL DEFAULT 'queued',
      updated_at INTEGER NOT NULL,
      error TEXT,
      PRIMARY KEY (message_id, device_id)
    );
  `);
  addColumn(db, 'deliveries', 'silent', 'INTEGER NOT NULL DEFAULT 0');
  addColumn(db, 'message_threads', 'environment_id', 'TEXT');
  return db;
}

export function transaction(db, callback) {
  db.exec('BEGIN');
  try {
    const result = callback();
    db.exec('COMMIT');
    return result;
  } catch (error) {
    db.exec('ROLLBACK');
    throw error;
  }
}

export function pruneDatabase(db, now) {
  db.prepare('DELETE FROM pairing WHERE expires_at<=?').run(now());
  // Retain delivery receipts and idempotency keys for seven days after expiry.
  db.prepare('DELETE FROM messages WHERE expires_at<?').run(
    now() - RETENTION_MS,
  );
}
