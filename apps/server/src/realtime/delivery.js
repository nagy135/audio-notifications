import { WebSocket, WebSocketServer } from 'ws';
import { randomUUID } from 'node:crypto';
import { hash } from '../lib/auth.js';
import { httpError } from '../lib/errors.js';

const DELIVERY_TIMEOUT_MS = 180_000;
const MAC_MODES = new Set(['mac-only', 'both', 'away']);
const ACK_STATUSES = new Set(['spoken', 'silent', 'failed', 'expired']);

export function createDeliveryService({
  db,
  now,
  rateLimiter,
  logger,
  playback,
}) {
  const clients = new Map();
  const wss = new WebSocketServer({ noServer: true, maxPayload: 4096 });
  const attempts = new WeakMap();

  function reject(req, socket, status, reason) {
    logger('ws_rejected', { ...attempts.get(req), status, reason });
    socket.once('finish', () => socket.destroy());
    socket.end(
      `HTTP/1.1 ${status} Rejected\r\nConnection: close\r\nContent-Length: 0\r\n\r\n`,
    );
  }

  // ws validates the handshake after our authentication checks.
  wss.on('wsClientError', (error, socket, req) => {
    reject(req, socket, req.method === 'GET' ? 400 : 405, error.message);
  });

  function expire() {
    // A message already being spoken gets its bounded delivery window to finish.
    const inFlight = [...clients.entries()]
      .filter(([, ws]) => ws.inflight)
      .map(([deviceId, ws]) => [deviceId, ws.inflight]);
    const exclusions = inFlight
      .map(() => '(device_id=? AND message_id=?)')
      .join(' OR ');
    db.prepare(
      `
      UPDATE deliveries SET status='expired',updated_at=?
      WHERE status='queued' AND silent=0
        AND message_id IN (SELECT id FROM messages WHERE expires_at<=?)
        ${exclusions ? `AND NOT (${exclusions})` : ''}
    `,
    ).run(now(), now(), ...inFlight.flat());
  }

  function pump(deviceId) {
    expire();
    deliverNext(deviceId);
    sendQueue(deviceId);
  }

  // Deliveries go out one at a time, so a listener can't count the rest itself.
  function sendQueue(deviceId) {
    const ws = clients.get(deviceId);
    if (!ws?.showsQueue || ws.readyState !== WebSocket.OPEN) return;
    const { waiting } = db
      .prepare(
        `
      SELECT COUNT(*) AS waiting FROM deliveries
      WHERE device_id=? AND status='queued' AND silent=0 AND message_id IS NOT ?
    `,
      )
      .get(deviceId, ws.inflight ?? null);
    if (waiting === ws.waiting) return;
    ws.waiting = waiting;
    ws.send(JSON.stringify({ type: 'queue', waiting }));
  }

  function deliverNext(deviceId) {
    const ws = clients.get(deviceId);
    if (!ws || ws.readyState !== WebSocket.OPEN || ws.inflight) return;
    const message = db
      .prepare(
        `
      SELECT m.*,d.silent,t.thread_id,t.thread_title,t.environment_id,p.project_id,p.project_name FROM messages m
      JOIN deliveries d ON d.message_id=m.id
      LEFT JOIN message_threads t ON t.message_id=m.id
      LEFT JOIN message_projects p ON p.message_id=m.id
      WHERE d.device_id=? AND d.status='queued' AND (d.silent=0 OR ?) AND (d.silent=1 OR ?)
      ORDER BY m.created_at,m.rowid LIMIT 1
    `,
      )
      // An older listener would read a history copy aloud. Skip those rows
      // until an upgraded listener connects, without blocking normal speech.
      .get(deviceId, ws.mode ? 1 : 0, ws.paused ? 0 : 1);
    if (!message) return;

    ws.inflight = message.id;
    ws.silent = Boolean(message.silent);
    ws.send(
      JSON.stringify({
        type: 'message',
        id: message.id,
        text: message.text,
        silent: ws.silent,
        threadId: message.thread_id ?? undefined,
        threadTitle: message.thread_title ?? undefined,
        environmentId: message.environment_id ?? undefined,
        projectId: message.project_id ?? undefined,
        projectName: message.project_name ?? undefined,
        createdAt: message.created_at,
        expiresAt: message.expires_at,
      }),
    );
    ws.deliveryTimer = setTimeout(() => {
      ws.disconnectReason = 'Delivery acknowledgement timed out';
      logger('ws_timeout', { ...ws.logContext, reason: ws.disconnectReason });
      ws.terminate();
    }, DELIVERY_TIMEOUT_MS);
  }

  // Only the two configured device tokens participate. A mode header alone
  // is never authority to control another device or see its lock state.
  function sendPlayback() {
    const phone = clients.get(playback.phone);
    if (!phone?.controls || phone.readyState !== WebSocket.OPEN) return;
    const mac = clients.get(playback.mac);
    const state = mac?.readyState === WebSocket.OPEN && mac.playback;
    phone.send(
      JSON.stringify({
        type: 'playback-state',
        online: Boolean(state),
        ...state,
      }),
    );
  }

  function setPlayback(deviceId, ws, frame) {
    if (
      deviceId !== playback.phone ||
      !ws.controls ||
      ws.readyState !== WebSocket.OPEN
    )
      return;
    const mac = clients.get(playback.mac);
    if (
      mac?.readyState !== WebSocket.OPEN ||
      !mac.playback ||
      frame.revision !== mac.playback.revision ||
      !['paused', 'macOnly'].includes(frame.control) ||
      typeof frame.value !== 'boolean'
    ) {
      sendPlayback();
      return;
    }
    const { revision, control, value } = frame;
    mac.send(
      JSON.stringify({ type: 'set-playback', revision, control, value }),
    );
  }

  function updateMode(deviceId, ws, frame) {
    const paused = frame.paused === true;
    ws.mode = paused ? 'away' : frame.mode;
    if (deviceId === playback.mac) {
      const { revision, macOnly, locked } = frame;
      ws.playback =
        typeof revision === 'string' &&
        revision.length === 36 &&
        typeof macOnly === 'boolean' &&
        typeof locked === 'boolean' &&
        typeof frame.paused === 'boolean'
          ? { revision, macOnly, locked, paused }
          : null;
      sendPlayback();
    }
    if (paused !== ws.paused) {
      ws.paused = paused;
      // Pause cancels speech on the Mac. Leave the audible row queued
      // until resume or expiry, but keep delivering silent history.
      if (paused && ws.inflight && !ws.silent) {
        clearTimeout(ws.deliveryTimer);
        ws.inflight = null;
      }
      pump(deviceId);
    }
  }

  function receive(deviceId, ws, raw) {
    try {
      if (clients.get(deviceId) !== ws) return;
      const frame = JSON.parse(raw.toString());
      if (frame.type === 'set-playback') {
        setPlayback(deviceId, ws, frame);
        return;
      }
      if (
        frame.type === 'mode' &&
        MAC_MODES.has(ws.mode) &&
        MAC_MODES.has(frame.mode)
      ) {
        updateMode(deviceId, ws, frame);
        return;
      }
      const ack = frame;
      if (
        ack.type !== 'ack' ||
        !ws.inflight ||
        ack.id !== ws.inflight ||
        // A Mac can skip speech and keep its own delivery as history only.
        (ack.status === 'silent' && !ws.silent && !MAC_MODES.has(ws.mode)) ||
        (ack.status === 'spoken' && ws.silent) ||
        !ACK_STATUSES.has(ack.status)
      )
        return;
      db.prepare(
        `
        UPDATE deliveries SET status=?,updated_at=?,error=?,silent=?
        WHERE device_id=? AND message_id=? AND status='queued'
      `,
      ).run(
        ack.status,
        now(),
        typeof ack.error === 'string' ? ack.error.slice(0, 200) : null,
        ws.silent || ack.status === 'silent' ? 1 : 0,
        deviceId,
        ack.id,
      );
      clearTimeout(ws.deliveryTimer);
      ws.inflight = null;
      pump(deviceId);
    } catch {
      ws.close(1008, 'Invalid listener frame');
    }
  }

  function connect(deviceId, ws, context, headers) {
    const mode = headers['x-audio-mode'];
    const paused = headers['x-audio-paused'] === 'true';
    // Persist identity so broadcasts sent during sleep or pause stay silent
    // on this Mac. Exclusivity only lives on a connected WebSocket.
    if (MAC_MODES.has(mode)) {
      db.prepare('INSERT OR IGNORE INTO mac_listeners VALUES(?)').run(deviceId);
      ws.paused = paused;
      ws.mode = paused ? 'away' : mode;
    } else if (mode === 'android') {
      ws.controls = headers['x-audio-controls'] === '1';
      ws.mode = mode;
    }
    ws.showsQueue = headers['x-audio-queue'] === '1';
    const previous = clients.get(deviceId);
    if (previous) {
      logger('ws_replaced', {
        ...previous.logContext,
        replacementConnectionId: context.connectionId,
      });
      previous.close(4000, 'Replaced by another connection');
    }
    clients.set(deviceId, ws);
    ws.logContext = { ...context, deviceId };
    const connectedAt = now();
    logger('ws_connected', ws.logContext);
    ws.alive = true;
    ws.on('pong', () => {
      ws.alive = true;
    });
    ws.on('error', (error) => {
      logger('ws_error', { ...ws.logContext, reason: error.message });
    });
    ws.on('close', (code, reason) => {
      logger('ws_disconnected', {
        ...ws.logContext,
        code,
        reason: ws.disconnectReason || reason.toString(),
        durationMs: Math.max(0, now() - connectedAt),
      });
      clearTimeout(ws.deliveryTimer);
      if (clients.get(deviceId) === ws) {
        clients.delete(deviceId);
        if (deviceId === playback.mac) sendPlayback();
      }
    });
    ws.on('message', (raw) => receive(deviceId, ws, raw));
    ws.send(JSON.stringify({ type: 'ready', deviceId }));
    if (deviceId === playback.phone || deviceId === playback.mac)
      sendPlayback();
    pump(deviceId);
  }

  function upgrade(req, socket, head) {
    const context = {
      connectionId: randomUUID(),
      remoteAddress: req.socket.remoteAddress,
      forwardedFor: req.headers['x-forwarded-for']?.slice(0, 200),
      path: req.url?.split('?')[0].slice(0, 200),
    };
    attempts.set(req, context);
    logger('ws_attempt', context);
    socket.on('error', (error) => {
      logger('ws_transport_error', { ...context, reason: error.message });
    });
    try {
      if (req.url !== '/v1/listen') throw httpError(404, 'Not found');
      rateLimiter.check(`ws:${req.socket.remoteAddress}`, 60);
      const bearer = req.headers.authorization?.replace(/^Bearer /, '') || '';
      const device = db
        .prepare('SELECT id FROM devices WHERE token_hash=?')
        .get(hash(bearer));
      if (!device) throw httpError(401, 'Unauthorized');
      wss.handleUpgrade(req, socket, head, (ws) =>
        connect(device.id, ws, context, req.headers),
      );
    } catch (error) {
      reject(req, socket, error.status || 400, error.message);
    }
  }

  function heartbeat() {
    for (const ws of clients.values()) {
      if (!ws.alive) {
        ws.disconnectReason = 'Heartbeat pong timed out';
        logger('ws_timeout', { ...ws.logContext, reason: ws.disconnectReason });
        ws.terminate();
      } else {
        ws.alive = false;
        ws.ping();
      }
    }
  }

  function pumpAll() {
    for (const deviceId of clients.keys()) pump(deviceId);
  }

  function isConnected(deviceId) {
    return clients.get(deviceId)?.readyState === WebSocket.OPEN;
  }

  function disconnect(deviceId) {
    const ws = clients.get(deviceId);
    if (ws) {
      logger('ws_revoked', ws.logContext);
      ws.close(4001, 'Device revoked');
    }
  }

  async function close() {
    for (const ws of clients.values()) {
      ws.disconnectReason = 'Server shutting down';
      ws.terminate();
    }
    await new Promise((resolve) => wss.close(resolve));
  }

  return {
    expire,
    pump,
    pumpAll,
    upgrade,
    heartbeat,
    isConnected,
    mode: (id) => (isConnected(id) ? clients.get(id).mode : undefined),
    disconnect,
    close,
  };
}
