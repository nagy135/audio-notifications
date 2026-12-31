import { randomUUID } from 'node:crypto';
import { hash } from '../lib/auth.js';
import { httpError } from '../lib/errors.js';
import { transaction } from '../storage/database.js';

function validateMessage(
  {
    text,
    deviceId,
    ttlSeconds,
    threadId,
    threadTitle,
    environmentId,
    projectId,
    projectName,
  },
  key,
) {
  if (typeof text !== 'string' || !text.trim() || text.length > 2000) {
    throw httpError(400, 'text must contain 1–2000 characters');
  }
  if (!Number.isInteger(ttlSeconds) || ttlSeconds < 1 || ttlSeconds > 86400) {
    throw httpError(400, 'ttlSeconds must be 1–86400');
  }
  if (deviceId !== undefined && typeof deviceId !== 'string') {
    throw httpError(400, 'deviceId must be a string');
  }
  if (
    projectId !== undefined &&
    (typeof projectId !== 'string' ||
      !/^[a-zA-Z0-9._:-]{1,128}$/.test(projectId))
  ) {
    throw httpError(400, 'Expected a projectId of 1–128 identifier characters');
  }
  if (projectName !== undefined || projectId !== undefined) {
    if (
      typeof projectName !== 'string' ||
      !projectName.trim() ||
      projectName.length > 160 ||
      /[\x00-\x1f\x7f]/.test(projectName)
    ) {
      throw httpError(
        400,
        'Expected a single-line projectName of 1–160 characters',
      );
    }
  }
  if (threadId !== undefined || threadTitle !== undefined) {
    if (
      typeof threadId !== 'string' ||
      !/^[a-zA-Z0-9._:-]{1,128}$/.test(threadId)
    ) {
      throw httpError(
        400,
        'Expected a threadId of 1–128 identifier characters',
      );
    }
    if (
      typeof threadTitle !== 'string' ||
      !threadTitle.trim() ||
      threadTitle.length > 80 ||
      /[\x00-\x1f\x7f]/.test(threadTitle)
    ) {
      throw httpError(
        400,
        'Expected a single-line threadTitle of 1–80 characters',
      );
    }
  }
  if (
    environmentId !== undefined &&
    (threadId === undefined ||
      typeof environmentId !== 'string' ||
      !/^[a-zA-Z0-9._:-]{1,128}$/.test(environmentId))
  ) {
    throw httpError(
      400,
      'Expected an environmentId of 1–128 identifier characters with a threadId',
    );
  }
  if (
    key !== undefined &&
    (typeof key !== 'string' || key.length > 128 || !key.length)
  ) {
    throw httpError(400, 'Invalid Idempotency-Key');
  }
}

export function createMessageService({ db, now, delivery }) {
  function get(id) {
    delivery.expire();
    const message = db
      .prepare(
        `SELECT id,text,created_at,expires_at,thread_id AS threadId,thread_title AS threadTitle,
                environment_id AS environmentId,
                project_id AS projectId,project_name AS projectName
                FROM messages LEFT JOIN message_threads t ON t.message_id=id
                LEFT JOIN message_projects p ON p.message_id=id WHERE id=?`,
      )
      .get(id);
    if (!message) throw httpError(404, 'Message not found');
    const deliveries = db
      .prepare(
        'SELECT device_id,status,updated_at,error,silent FROM deliveries WHERE message_id=?',
      )
      .all(id)
      .map((row) => ({ ...row, silent: Boolean(row.silent) }));
    return { ...message, deliveries };
  }

  function send(
    {
      text,
      deviceId,
      ttlSeconds = 300,
      threadId,
      threadTitle,
      environmentId,
      projectId,
      projectName,
    },
    key,
  ) {
    validateMessage(
      {
        text,
        deviceId,
        ttlSeconds,
        threadId,
        threadTitle,
        environmentId,
        projectId,
        projectName,
      },
      key,
    );
    // Keep retries of existing unthreaded messages compatible with stored hashes.
    const payload = [text.trim(), deviceId ?? null, ttlSeconds];
    if (threadId) payload.push(threadId, threadTitle.trim());
    if (projectName)
      payload.push({ projectId, projectName: projectName.trim() });
    if (environmentId) payload.push({ environmentId });
    const fingerprint = hash(JSON.stringify(payload));
    const existing =
      key &&
      db
        .prepare('SELECT id,payload_hash FROM messages WHERE idempotency_key=?')
        .get(key);
    if (existing) {
      if (existing.payload_hash !== fingerprint) {
        throw httpError(
          409,
          'Idempotency-Key already used with different content',
        );
      }
      return { message: get(existing.id), created: false };
    }

    const recipients =
      deviceId === undefined
        ? db
            .prepare(
              `SELECT id, device_id IS NOT NULL AS mac FROM devices
            LEFT JOIN mac_listeners ON device_id=id`,
            )
            .all()
        : db.prepare('SELECT id FROM devices WHERE id=?').all(deviceId);
    if (!recipients.length) {
      throw httpError(409, 'No paired recipient; pair your phone first');
    }

    // Choose once, before enqueueing. Reconnects and idempotent retries must
    // never turn a history copy into a second playback.
    const exclusive = recipients.find(
      (r) => r.mac && delivery.mode(r.id) === 'mac-only',
    );
    const id = randomUUID();
    const createdAt = now();
    transaction(db, () => {
      db.prepare('INSERT INTO messages VALUES(?,?,?,?,?,?)').run(
        id,
        text.trim(),
        createdAt,
        createdAt + ttlSeconds * 1000,
        key ?? null,
        fingerprint,
      );
      if (threadId) {
        db.prepare(
          'INSERT INTO message_threads(message_id,thread_id,thread_title,environment_id) VALUES(?,?,?,?)',
        ).run(id, threadId, threadTitle.trim(), environmentId ?? null);
      }
      if (projectName) {
        db.prepare('INSERT INTO message_projects VALUES(?,?,?)').run(
          id,
          projectId ?? null,
          projectName.trim(),
        );
      }
      for (const recipient of recipients) {
        const silent = exclusive
          ? recipient !== exclusive
          : recipient.mac && delivery.mode(recipient.id) !== 'both';
        db.prepare(
          'INSERT INTO deliveries(message_id,device_id,updated_at,silent) VALUES(?,?,?,?)',
        ).run(id, recipient.id, createdAt, silent ? 1 : 0);
      }
    });
    for (const recipient of recipients) delivery.pump(recipient.id);
    return { message: get(id), created: true };
  }

  return { get, send };
}
