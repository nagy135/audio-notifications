import { test } from 'node:test';
import assert from 'node:assert/strict';
import { once } from 'node:events';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import http from 'node:http';
import { WebSocket } from 'ws';
import { createServer } from '../src/server.js';
import { openDatabase } from '../src/storage/database.js';
import { PREVIEW_TEXT } from '../src/services/speech.js';
const token = 'test-token-with-at-least-32-characters';
async function setup(t, opts = {}) {
  const app = createServer({ token, logger: () => {}, ...opts });
  app.server.listen(0, '127.0.0.1');
  await once(app.server, 'listening');
  t.after(() => app.close());
  const base = `http://127.0.0.1:${app.server.address().port}`;
  async function api(path, data, headers = {}, method) {
    const res = await fetch(base + path, {
      method: method || (data ? 'POST' : 'GET'),
      headers: {
        Authorization: `Bearer ${token}`,
        'Content-Type': 'application/json',
        ...headers,
      },
      body: data ? JSON.stringify(data) : undefined,
    });
    return { status: res.status, body: await res.json() };
  }
  async function pair() {
    const { body } = await api('/v1/pairing', {});
    return (await api('/v1/pair', { code: body.code })).body;
  }
  function listen(device, options = {}) {
    const ws = new WebSocket(base.replace('http:', 'ws:') + '/v1/listen', {
      headers: { Authorization: `Bearer ${device.token}` },
      ...options,
    });
    const queue = [],
      waiting = [];
    ws.on('message', (data) => {
      const m = JSON.parse(data);
      const w = waiting.shift();
      w ? w(m) : queue.push(m);
    });
    return {
      ws,
      next: () =>
        queue.length
          ? Promise.resolve(queue.shift())
          : Promise.race([
              new Promise((resolve) => waiting.push(resolve)),
              new Promise((_, reject) => {
                const timer = setTimeout(
                  () => reject(new Error('No websocket message')),
                  3000,
                );
                timer.unref();
              }),
            ]),
    };
  }
  return { app, api, pair, listen, base };
}
test('auth, input validation, one-time pairing and device credential isolation', async (t) => {
  const { api } = await setup(t);
  assert.equal(
    (await api('/v1/devices', undefined, { Authorization: '' })).status,
    401,
  );
  assert.equal((await api('/v1/messages', { text: 'hello' })).status, 409);
  const { body: p } = await api('/v1/pairing', {});
  const d = await api('/v1/pair', { code: p.code });
  assert.equal(d.status, 201);
  assert.equal((await api('/v1/pair', { code: p.code })).status, 401);
  assert.equal(
    (
      await api(
        '/v1/messages',
        { text: 'hello' },
        { Authorization: `Bearer ${d.body.token}` },
      )
    ).status,
    401,
  );
  for (const data of [
    { text: '' },
    { text: 'x'.repeat(2001) },
    { text: 'ok', ttlSeconds: -1 },
    { text: 'ok', deviceId: 4 },
  ])
    assert.equal((await api('/v1/messages', data)).status, 400);
});
test('ordered delivery, acknowledgement, idempotency and reconnect without repeats', async (t) => {
  const { api, pair, listen } = await setup(t);
  const d = await pair();
  const c = listen(d);
  assert.equal((await c.next()).type, 'ready');
  const first = await api(
    '/v1/messages',
    { text: 'first' },
    { 'Idempotency-Key': 'same' },
  );
  assert.equal(first.status, 202);
  const m = await c.next();
  assert.equal(m.text, 'first');
  assert.equal(
    (
      await api(
        '/v1/messages',
        { text: 'first' },
        { 'Idempotency-Key': 'same' },
      )
    ).body.id,
    first.body.id,
  );
  assert.equal(
    (
      await api(
        '/v1/messages',
        { text: 'different' },
        { 'Idempotency-Key': 'same' },
      )
    ).status,
    409,
  );
  const second = await api('/v1/messages', { text: 'second' });
  c.ws.send(JSON.stringify({ type: 'ack', id: m.id, status: 'spoken' }));
  assert.equal((await c.next()).id, second.body.id);
  assert.equal(
    (await api('/v1/messages/' + m.id)).body.deliveries[0].status,
    'spoken',
  );
  c.ws.terminate();
  await once(c.ws, 'close');
  const c2 = listen(d);
  await c2.next();
  assert.equal((await c2.next()).id, second.body.id);
  c2.ws.send(
    JSON.stringify({
      type: 'ack',
      id: second.body.id,
      status: 'failed',
      error: 'No voice installed',
    }),
  );
  await new Promise((r) => setTimeout(r, 30));
  assert.equal(
    (await api('/v1/messages/' + second.body.id)).body.deliveries[0].status,
    'failed',
  );
});
test('expired messages are not replayed; targeted delivery and revocation', async (t) => {
  let clock = Date.now();
  const { api, pair, listen } = await setup(t, { now: () => clock });
  const a = await pair(),
    b = await pair();
  const old = await api('/v1/messages', { text: 'stale', ttlSeconds: 1 });
  clock += 2000;
  assert.equal(
    (await api('/v1/messages/' + old.body.id)).body.deliveries[0].status,
    'expired',
  );
  const m = await api('/v1/messages', { text: 'only A', deviceId: a.deviceId });
  assert.equal(m.body.deliveries.length, 1);
  const c = listen(a);
  await c.next();
  assert.equal((await c.next()).text, 'only A');
  const closed = once(c.ws, 'close');
  await api('/v1/devices/' + a.deviceId, undefined, {}, 'DELETE');
  assert.equal((await closed)[0], 4001);
  assert.equal((await api('/v1/devices')).body.devices[0].id, b.deviceId);
});
test('queued messages survive a server restart', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'audio-test-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const database = join(dir, 'db.sqlite');
  let app = createServer({ token, database });
  app.db
    .prepare('INSERT INTO devices VALUES(?,?,?,?)')
    .run('device', 'phone', 'hash', 1);
  app.db
    .prepare('INSERT INTO messages VALUES(?,?,?,?,?,?)')
    .run('message', 'persist me', 1, Date.now() + 60000, null, 'hash');
  app.db
    .prepare(
      'INSERT INTO deliveries(message_id,device_id,updated_at) VALUES(?,?,?)',
    )
    .run('message', 'device', 1);
  await app.close();
  app = createServer({ token, database });
  assert.equal(
    app.db.prepare('SELECT text FROM messages').get().text,
    'persist me',
  );
  assert.equal(
    app.db.prepare('SELECT status FROM deliveries').get().status,
    'queued',
  );
  await app.close();
});

test('expiry does not invalidate a message already being spoken', async (t) => {
  let clock = Date.now();
  const { api, pair, listen } = await setup(t, { now: () => clock });
  const device = await pair(),
    c = listen(device);
  await c.next();
  const sent = await api('/v1/messages', {
    text: 'already speaking',
    ttlSeconds: 1,
  });
  await c.next();
  clock += 2000;
  assert.equal(
    (await api('/v1/messages/' + sent.body.id)).body.deliveries[0].status,
    'queued',
  );
  c.ws.send(
    JSON.stringify({ type: 'ack', id: sent.body.id, status: 'spoken' }),
  );
  await new Promise((r) => setTimeout(r, 30));
  assert.equal(
    (await api('/v1/messages/' + sent.body.id)).body.deliveries[0].status,
    'spoken',
  );
});

test('HTTP routes preserve JSON errors, body limits and response headers', async (t) => {
  const { api, base } = await setup(t);
  assert.deepEqual(await api('/health', undefined, { Authorization: '' }), {
    status: 200,
    body: { ok: true },
  });
  assert.equal((await api('/missing')).status, 404);
  assert.equal((await api('/v1/messages/missing')).status, 404);

  for (const body of ['{', 'null', '[]', '"text"']) {
    const response = await fetch(base + '/v1/messages', {
      method: 'POST',
      headers: { Authorization: `Bearer ${token}` },
      body,
    });
    assert.equal(response.status, 400);
    assert.equal(response.headers.get('content-type'), 'application/json');
    assert.equal(response.headers.get('cache-control'), 'no-store');
    assert.equal(response.headers.get('x-content-type-options'), 'nosniff');
    assert.deepEqual(await response.json(), {
      error: 'Expected a JSON object',
    });
  }

  const oversized = await api('/v1/messages', { text: 'x'.repeat(8192) });
  assert.equal(oversized.status, 413);
  assert.equal(oversized.body.error, 'Request too large');
});

test('pairing expires and rate limits reset after one minute', async (t) => {
  let clock = Date.now();
  const { api } = await setup(t, { now: () => clock });
  const { body: pairing } = await api('/v1/pairing', {});
  clock = pairing.expiresAt;
  for (let attempt = 0; attempt < 10; attempt++) {
    assert.equal((await api('/v1/pair', { code: pairing.code })).status, 401);
  }
  assert.equal((await api('/v1/pair', { code: pairing.code })).status, 429);
  clock += 60_001;
  const { body: fresh } = await api('/v1/pairing', {});
  assert.equal((await api('/v1/pair', { code: fresh.code })).status, 201);
});

test('WebSocket authentication and malformed acknowledgements preserve queued delivery', async (t) => {
  const { api, pair, listen } = await setup(t);
  const unauthorized = listen({ token });
  const rejected = once(unauthorized.ws, 'error');
  const closed = new Promise((resolve) =>
    unauthorized.ws.once('close', resolve),
  );
  assert.match((await rejected)[0].message, /401/);
  await closed;

  const device = await pair();
  const client = listen(device);
  await client.next();
  assert.equal((await api('/v1/devices')).body.devices[0].connected, true);
  const sent = await api('/v1/messages', { text: 'retry after invalid ack' });
  await client.next();
  const disconnected = once(client.ws, 'close');
  client.ws.send('{');
  assert.equal((await disconnected)[0], 1008);
  assert.equal(
    (await api('/v1/messages/' + sent.body.id)).body.deliveries[0].status,
    'queued',
  );

  const reconnected = listen(device);
  await reconnected.next();
  assert.equal((await reconnected.next()).id, sent.body.id);
});

test('connection logs correlate attempts, replacements, revocation and disconnects without credentials', async (t) => {
  const events = [];
  const { api, pair, listen } = await setup(t, {
    logger: (event, details) => events.push({ event, ...details }),
  });
  const device = await pair();
  const first = listen(device);
  await first.next();
  const firstClosed = once(first.ws, 'close');
  const second = listen(device);
  await second.next();
  assert.equal((await firstClosed)[0], 4000);
  assert.equal((await api('/v1/devices')).body.devices[0].connected, true);

  const secondClosed = once(second.ws, 'close');
  await api('/v1/devices/' + device.deviceId, undefined, {}, 'DELETE');
  assert.equal((await secondClosed)[0], 4001);
  const connections = events.filter(({ event }) => event === 'ws_connected');
  assert.equal(connections.length, 2);
  for (const connection of connections) {
    assert.equal(connection.deviceId, device.deviceId);
    assert(
      events.some(
        ({ event, connectionId }) =>
          event === 'ws_attempt' && connectionId === connection.connectionId,
      ),
    );
    assert(
      events.some(
        ({ event, connectionId, code, durationMs }) =>
          event === 'ws_disconnected' &&
          connectionId === connection.connectionId &&
          [4000, 4001].includes(code) &&
          durationMs >= 0,
      ),
    );
  }
  assert(
    events.some(
      ({ event, replacementConnectionId }) =>
        event === 'ws_replaced' &&
        replacementConnectionId === connections[1].connectionId,
    ),
  );
  assert(
    events.some(
      ({ event, deviceId }) =>
        event === 'ws_revoked' && deviceId === device.deviceId,
    ),
  );
  const serialized = JSON.stringify(events);
  assert(!serialized.includes(device.token));
  assert(!serialized.includes(token));
});

test('failed authentication, malformed upgrades, pairing and plain HTTP listener requests are logged', async (t) => {
  const events = [];
  const { base, api, pair } = await setup(t, {
    logger: (event, details) => events.push({ event, ...details }),
  });
  async function upgrade(path, bearer, key = 'not-a-valid-key') {
    return new Promise((resolve, reject) => {
      const req = http.get(
        base + path,
        {
          headers: {
            Authorization: `Bearer ${bearer}`,
            Connection: 'Upgrade',
            Upgrade: 'websocket',
            'Sec-WebSocket-Key': key,
            'Sec-WebSocket-Version': '13',
          },
        },
        (res) => {
          res.resume();
          res.on('end', () => resolve(res.statusCode));
        },
      );
      req.on('error', reject);
    });
  }
  assert.equal(await upgrade('/v1/listen', token), 401);
  const device = await pair();
  assert.equal(await upgrade('/v1/listen', device.token), 400);
  assert.equal(await upgrade('/wrong?secret=private-query', device.token), 404);
  assert.equal((await api('/v1/listen')).status, 426);
  assert.equal(
    (await api('/v1/pair', { code: 'private-pairing-code' })).status,
    401,
  );
  assert(
    events.some(
      ({ event, status, reason }) =>
        event === 'ws_rejected' && status === 401 && reason === 'Unauthorized',
    ),
  );
  assert(
    events.some(
      ({ event, status, reason }) =>
        event === 'ws_rejected' &&
        status === 400 &&
        /Sec-WebSocket-Key/.test(reason),
    ),
  );
  assert(
    events.some(
      ({ event, status }) => event === 'ws_rejected' && status === 404,
    ),
  );
  assert(
    events.some(
      ({ event, status }) => event === 'ws_rejected' && status === 426,
    ),
  );
  assert(
    events.some(
      ({ event, status }) =>
        event === 'device_pairing_failed' && status === 401,
    ),
  );
  const serialized = JSON.stringify(events);
  for (const secret of [
    token,
    device.token,
    'private-query',
    'private-pairing-code',
  ])
    assert(!serialized.includes(secret));
});

test('heartbeat failures log the device and timeout reason before disconnecting', async (t) => {
  const events = [];
  const disconnected = Promise.withResolvers();
  const { pair, listen } = await setup(t, {
    heartbeatIntervalMs: 50,
    logger: (event, details) => {
      events.push({ event, ...details });
      if (event === 'ws_disconnected') disconnected.resolve();
    },
  });
  const device = await pair();
  const client = listen(device, { autoPong: false });
  await client.next();
  const closed = once(client.ws, 'close');
  assert.equal((await closed)[0], 1006);
  await disconnected.promise;
  assert(
    events.some(
      ({ event, deviceId, reason }) =>
        event === 'ws_timeout' &&
        deviceId === device.deviceId &&
        reason === 'Heartbeat pong timed out',
    ),
  );
  assert(
    events.some(
      ({ event, deviceId, reason, code }) =>
        event === 'ws_disconnected' &&
        deviceId === device.deviceId &&
        code === 1006 &&
        reason === 'Heartbeat pong timed out',
    ),
  );
});

// A minimal PCM WAV keeps transport tests independent of model downloads.
function testWav() {
  const wav = Buffer.alloc(46);
  wav.write('RIFF');
  wav.writeUInt32LE(38, 4);
  wav.write('WAVEfmt ', 8);
  wav.writeUInt32LE(16, 16);
  wav.writeUInt16LE(1, 20);
  wav.writeUInt16LE(1, 22);
  wav.writeUInt32LE(24000, 24);
  wav.writeUInt32LE(48000, 28);
  wav.writeUInt16LE(2, 32);
  wav.writeUInt16LE(16, 34);
  wav.write('data', 36);
  wav.writeUInt32LE(2, 40);
  return wav;
}

async function speechWorker(t, respond) {
  const worker = http.createServer(async (req, res) => {
    if (req.url === '/health') {
      res.end('{}');
      return;
    }
    let body = '';
    for await (const chunk of req) body += chunk;
    await respond(JSON.parse(body), res);
  });
  worker.listen(0, '127.0.0.1');
  await once(worker, 'listening');
  t.after(
    () =>
      new Promise((resolve) => {
        worker.close(resolve);
        worker.closeAllConnections();
      }),
  );
  return `http://127.0.0.1:${worker.address().port}`;
}

function speechRequest(base, device, payload) {
  return fetch(base + '/v1/speech', {
    method: 'POST',
    headers: {
      Authorization: `Bearer ${device.token}`,
      'Content-Type': 'application/json',
    },
    body: JSON.stringify(payload),
  });
}

test('Kokoro audio is device scoped, previews use fixed text, and voice choices are validated', async (t) => {
  const calls = [];
  const kokoroUrl = await speechWorker(t, (body, res) => {
    calls.push(body);
    res.writeHead(200, { 'Content-Type': 'audio/wav' });
    res.end(testWav());
  });
  const { api, pair, base } = await setup(t, { kokoroUrl });
  const a = await pair(),
    b = await pair();
  assert.equal((await api('/v1/voices')).status, 401);
  const catalog = await api('/v1/voices', undefined, {
    Authorization: `Bearer ${a.token}`,
  });
  assert.equal(catalog.body.available, true);
  assert.equal(catalog.body.voices.length, 10);
  const sent = await api('/v1/messages', {
    text: 'Only phone A can get this audio.',
    deviceId: a.deviceId,
  });
  assert.equal(
    (await speechRequest(base, b, { messageId: sent.body.id })).status,
    404,
  );
  assert.equal(
    (await speechRequest(base, { token }, { messageId: sent.body.id })).status,
    401,
  );
  assert.equal(
    (
      await speechRequest(base, a, {
        messageId: sent.body.id,
        voice: '../../bad',
      })
    ).status,
    400,
  );
  assert.equal(
    (await speechRequest(base, a, { text: 'arbitrary text' })).status,
    400,
  );
  const audio = await speechRequest(base, a, {
    messageId: sent.body.id,
    voice: 'bf_emma',
  });
  assert.equal(audio.status, 200);
  assert.equal(audio.headers.get('cache-control'), 'no-store');
  assert.equal(audio.headers.get('content-type'), 'audio/wav');
  assert.deepEqual(Buffer.from(await audio.arrayBuffer()), testWav());
  assert.deepEqual(calls[0], {
    text: 'Only phone A can get this audio.',
    voice: 'bf_emma',
  });
  const preview = await speechRequest(base, a, {
    preview: true,
    text: 'Do not synthesize this',
  });
  assert.equal(preview.status, 200);
  await preview.arrayBuffer();
  assert.equal(calls[1].text, PREVIEW_TEXT);
  assert.equal(
    (await api('/v1/messages/' + sent.body.id)).body.deliveries[0].status,
    'queued',
  );
});

test('Kokoro cache shares concurrent synthesis and re-checks expiry and revocation', async (t) => {
  let release,
    calls = 0,
    clock = Date.now();
  const gate = new Promise((resolve) => {
    release = resolve;
  });
  const kokoroUrl = await speechWorker(t, async (_body, res) => {
    calls++;
    await gate;
    res.writeHead(200, { 'Content-Type': 'audio/wav' });
    res.end(testWav());
  });
  const { api, pair, base } = await setup(t, { kokoroUrl, now: () => clock });
  const device = await pair();
  const sent = await api('/v1/messages', {
    text: 'Shared generation',
    ttlSeconds: 600,
  });
  const payload = { messageId: sent.body.id };
  const first = speechRequest(base, device, payload),
    second = speechRequest(base, device, payload);
  // Wait for the worker without assuming machine timing.
  for (let i = 0; !calls && i < 100; i++)
    await new Promise((resolve) => setTimeout(resolve, 5));
  assert.equal(calls, 1);
  release();
  for (const response of await Promise.all([first, second])) {
    assert.equal(response.status, 200);
    await response.arrayBuffer();
  }
  await (await speechRequest(base, device, payload)).arrayBuffer();
  assert.equal(calls, 1);
  clock += 120_001;
  await (await speechRequest(base, device, payload)).arrayBuffer();
  assert.equal(calls, 2);
  clock += 600_000;
  assert.equal((await speechRequest(base, device, payload)).status, 410);
  await api('/v1/devices/' + device.deviceId, undefined, {}, 'DELETE');
  assert.equal(
    (await speechRequest(base, device, { preview: true })).status,
    401,
  );
});

// Wait until the server has read the POST, without waiting for its WAV.
async function enqueueSpeech({ app, base }, device, payload) {
  const received = new Promise((resolve) => {
    app.server.once('request', (req) =>
      req.once('end', () => setImmediate(resolve)),
    );
  });
  const response = speechRequest(base, device, payload);
  await received;
  return { response };
}

test('different Kokoro voices take turns and duplicates share queued work', async (t) => {
  const gate = Promise.withResolvers();
  const started = Promise.withResolvers();
  const calls = [];
  const kokoroUrl = await speechWorker(t, async ({ voice }, res) => {
    calls.push(voice);
    started.resolve();
    await gate.promise;
    const wav = testWav();
    wav.writeInt16LE(calls.length, 44);
    res.writeHead(200, { 'Content-Type': 'audio/wav' });
    res.end(wav);
  });
  const server = await setup(t, { kokoroUrl });
  const mac = await server.pair(),
    phone = await server.pair();
  const { body } = await server.api('/v1/messages', { text: 'Two voices' });
  const payload = { messageId: body.id, voice: 'af_sarah' };
  const first = speechRequest(server.base, mac, payload);
  await started.promise;
  const heart = { ...payload, voice: 'af_heart' };
  const second = await enqueueSpeech(server, phone, heart);
  const third = await enqueueSpeech(server, mac, {
    ...payload,
    voice: 'af_bella',
  });
  const duplicate = await enqueueSpeech(server, mac, heart);
  assert.deepEqual(calls, ['af_sarah']);
  gate.resolve();
  const samples = await Promise.all(
    [first, second.response, third.response, duplicate.response].map(
      async (request) => {
        const response = await request;
        assert.equal(response.status, 200);
        return Buffer.from(await response.arrayBuffer()).readInt16LE(44);
      },
    ),
  );
  assert.deepEqual(samples, [1, 2, 3, 2]);
  assert.deepEqual(calls, ['af_sarah', 'af_heart', 'af_bella']);
});

test('queue skips expired work, drops revoked listeners and continues after worker failure', async (t) => {
  let clock = Date.now();
  const gate = Promise.withResolvers();
  const calls = [];
  const kokoroUrl = await speechWorker(t, async ({ voice }, res) => {
    calls.push(voice);
    if (voice === 'af_sarah') {
      await gate.promise;
      res.writeHead(503);
      res.end(JSON.stringify({ error: 'Speech synthesis failed' }));
    } else if (calls.length === 2) {
      res.writeHead(503);
      res.end(JSON.stringify({ error: 'Speech engine busy' }));
    } else {
      res.writeHead(200, { 'Content-Type': 'audio/wav' });
      res.end(testWav());
    }
  });
  const server = await setup(t, { kokoroUrl, now: () => clock });
  const a = await server.pair(),
    b = await server.pair();
  const { body } = await server.api('/v1/messages', {
    text: 'Short lived',
    ttlSeconds: 1,
  });
  const first = await enqueueSpeech(server, a, {
    preview: true,
    voice: 'af_sarah',
  });
  const expired = await enqueueSpeech(server, a, {
    messageId: body.id,
    voice: 'af_bella',
  });
  const revoked = await enqueueSpeech(server, b, { preview: true });
  const valid = await enqueueSpeech(server, a, { preview: true });
  clock += 2000;
  await server.api('/v1/devices/' + b.deviceId, undefined, {}, 'DELETE');
  gate.resolve();
  assert.equal((await first.response).status, 503);
  assert.equal((await expired.response).status, 410);
  assert.equal((await revoked.response).status, 401);
  assert.equal((await valid.response).status, 200);
  assert.deepEqual(calls, ['af_sarah', 'af_heart', 'af_heart']);
});

test('unavailable, corrupt, oversized and stalled Kokoro responses fail promptly without blocking delivery', async (t) => {
  let mode = 'unavailable';
  const kokoroUrl = await speechWorker(t, (_body, res) => {
    if (mode === 'unavailable') {
      res.writeHead(503);
      res.end();
    } else if (mode === 'corrupt') {
      res.writeHead(200, { 'Content-Type': 'audio/wav' });
      res.end('bad wav');
    } else if (mode === 'oversized') {
      res.writeHead(200, { 'Content-Type': 'audio/wav' });
      res.end(Buffer.alloc(8 * 1024 * 1024 + 1));
    } else {
      res.writeHead(200, { 'Content-Type': 'audio/wav' });
      res.flushHeaders();
    }
  });
  const { api, pair, listen, base } = await setup(t, {
    kokoroUrl,
    speechTimeoutMs: 200,
  });
  const device = await pair();
  const client = listen(device);
  await client.next();
  const sent = await api('/v1/messages', {
    text: 'Still delivered when Kokoro is broken.',
  });
  assert.equal((await client.next()).id, sent.body.id);
  for (const [scenario, status] of [
    ['unavailable', 503],
    ['corrupt', 502],
    ['oversized', 502],
    ['stalled', 503],
  ]) {
    mode = scenario;
    const response = await speechRequest(base, device, {
      messageId: sent.body.id,
    });
    assert.equal(response.status, status, scenario);
    await response.json();
  }
  client.ws.send(
    JSON.stringify({ type: 'ack', id: sent.body.id, status: 'spoken' }),
  );
  const next = await api('/v1/messages', {
    text: 'Next notification after Android fallback.',
  });
  assert.equal((await client.next()).id, next.body.id);
  assert.equal(
    (await api('/v1/messages/' + sent.body.id)).body.deliveries[0].status,
    'spoken',
  );
});

test('Kokoro does not return audio if a message expires during generation', async (t) => {
  let clock = Date.now();
  const kokoroUrl = await speechWorker(t, (_body, res) => {
    clock += 2000;
    res.writeHead(200, { 'Content-Type': 'audio/wav' });
    res.end(testWav());
  });
  const { api, pair, base } = await setup(t, { kokoroUrl, now: () => clock });
  const device = await pair();
  const sent = await api('/v1/messages', {
    text: 'Expired while generating',
    ttlSeconds: 1,
  });
  assert.equal(
    (await speechRequest(base, device, { messageId: sent.body.id })).status,
    410,
  );
});

test('thread details travel with each delivery, survive retries and stay out of speech', async (t) => {
  const { api, pair, listen, app } = await setup(t);
  const device = await pair();
  const thread = {
    threadId: 'job:a.1-2',
    threadTitle: 'Žilina build',
    environmentId: 'mac-1',
    projectId: 'p:1',
    projectName: 'Audio',
  };
  const payload = { text: 'Ready.', ...thread };
  const headers = { 'Idempotency-Key': 'threaded' };
  const first = await api('/v1/messages', payload, headers);
  assert.equal(first.status, 202);
  assert.equal(first.body.threadTitle, thread.threadTitle);
  assert.equal(
    (await api('/v1/messages', payload, headers)).body.id,
    first.body.id,
  );
  for (const changes of [
    { threadId: 'b' },
    { threadTitle: 'another' },
    { projectId: 'p:2' },
    { projectName: 'Other' },
    { environmentId: 'mac-2' },
    { environmentId: undefined },
  ]) {
    assert.equal(
      (await api('/v1/messages', { ...payload, ...changes }, headers)).status,
      409,
    );
  }
  for (const changes of [
    { threadId: undefined },
    { threadTitle: undefined },
    { threadId: 3 },
    { threadId: ' ' },
    { threadTitle: '\n' },
    { threadTitle: 'x'.repeat(81) },
    { threadId: 'x'.repeat(129) },
    { projectId: 'bad id' },
    { environmentId: 'bad/id' },
    { threadId: undefined, threadTitle: undefined },
    { projectName: undefined },
    { projectName: ' ' },
    { projectName: 'test\n' },
    { projectName: 'x'.repeat(161) },
  ]) {
    assert.equal(
      (await api('/v1/messages', { ...payload, ...changes })).status,
      400,
    );
  }
  const b = { ...payload, threadId: 'other', threadTitle: 'Other' };
  const c = { ...payload, text: 'Next.', environmentId: undefined };
  for (const item of [b, c]) await api('/v1/messages', item);
  const client = listen(device);
  await client.next();
  for (const item of [payload, b, c]) {
    const {
      id,
      text,
      threadId,
      threadTitle,
      environmentId,
      projectId,
      projectName,
    } = await client.next();
    assert.deepEqual(
      { text, threadId, threadTitle, environmentId, projectId, projectName },
      item,
    );
    const status = (await api('/v1/messages/' + id)).body;
    assert.equal(status.threadId, threadId);
    assert.equal(status.threadTitle, threadTitle);
    assert.equal(status.environmentId ?? undefined, environmentId);
    assert.equal(status.projectName, projectName);
    assert.equal(status.projectId, projectId);
    client.ws.send(JSON.stringify({ type: 'ack', id, status: 'spoken' }));
  }
  app.db.prepare('DELETE FROM messages WHERE id=?').run(first.body.id);
  assert.equal(
    app.db.prepare('SELECT count(*) AS n FROM message_threads').get().n,
    2,
  );
});

test('threads saved before environment IDs survive the upgrade', () => {
  const folder = mkdtempSync(join(tmpdir(), 'audio-upgrade-'));
  const path = join(folder, 'audio.db');
  try {
    const old = openDatabase(path);
    old.exec(`
      ALTER TABLE message_threads DROP COLUMN environment_id;
      INSERT INTO messages VALUES('m','Hi',1,2,NULL,'hash');
      INSERT INTO message_threads VALUES('m','t','Title');
    `);
    old.close();
    const db = openDatabase(path);
    assert.deepEqual(
      { ...db.prepare('SELECT * FROM message_threads').get() },
      {
        message_id: 'm',
        thread_id: 't',
        thread_title: 'Title',
        environment_id: null,
      },
    );
    db.close();
  } finally {
    rmSync(folder, { recursive: true });
  }
});

function modeHeaders(device, mode) {
  return {
    headers: { Authorization: 'Bearer ' + device.token, 'X-Audio-Mode': mode },
  };
}

test('broadcast routing follows live Mac mode, locks and disconnections without changing queued copies', async (t) => {
  const { api, pair, listen } = await setup(t);
  const mac = await pair(),
    phone = await pair();
  const desktop = listen(mac, modeHeaders(mac, 'mac-only'));
  const mobile = listen(phone, modeHeaders(phone, 'android'));
  await desktop.next();
  await mobile.next();
  async function checkRoute(text, macSilent, phoneSilent) {
    const { body } = await api(
      '/v1/messages',
      { text },
      { 'Idempotency-Key': text },
    );
    for (const [device, silent] of [
      [mac, macSilent],
      [phone, phoneSilent],
    ]) {
      assert.equal(
        body.deliveries.find((d) => d.device_id === device.deviceId).silent,
        silent,
      );
    }
    return body.id;
  }
  async function change(mode) {
    desktop.ws.send(JSON.stringify({ type: 'mode', mode }));
    desktop.ws.ping();
    await once(desktop.ws, 'pong');
    const { body } = await api('/v1/devices');
    assert.equal(body.devices.find((d) => d.id === mac.deviceId).mode, mode);
  }
  const first = await checkRoute('desktop', false, true);
  assert.equal((await desktop.next()).silent, false);
  assert.equal((await mobile.next()).silent, true);
  await change('away');
  const second = await checkRoute('locked', true, false);
  await change('mac-only');
  assert.equal(await checkRoute('locked', true, false), second);
  await checkRoute('unlocked', false, true);
  for (const [listener, status] of [
    [desktop, 'spoken'],
    [mobile, 'silent'],
  ]) {
    listener.ws.send(JSON.stringify({ type: 'ack', id: first, status }));
    const frame = await listener.next();
    assert.equal(frame.id, second);
    assert.equal(frame.silent, listener === desktop);
  }
  const receipts = (await api('/v1/messages/' + first)).body.deliveries;
  assert.deepEqual(receipts.map((d) => d.status).sort(), ['silent', 'spoken']);
  const targeted = await api('/v1/messages', {
    text: 'phone only',
    deviceId: phone.deviceId,
  });
  assert.equal(targeted.body.deliveries[0].silent, false);
  await change('both');
  await checkRoute('shared', false, false);
  await change('mac-only');
  desktop.ws.close();
  await once(desktop.ws, 'close');
  await checkRoute('paused', true, false);
});

test('a Mac can save its own audible delivery silently without changing other recipients', async (t) => {
  const now = Date.now();
  const { api, pair, listen } = await setup(t, { now: () => now });
  const mac = await pair();
  const phone = await pair();
  const desktop = listen(mac, modeHeaders(mac, 'both'));
  const mobile = listen(phone, modeHeaders(phone, 'android'));
  await desktop.next();
  await mobile.next();
  const { body } = await api('/v1/messages', { text: 'skip on Mac' });
  for (const client of [desktop, mobile]) {
    const message = await client.next();
    assert.equal(message.createdAt, now);
    assert.equal(message.silent, false);
    client.ws.send(
      JSON.stringify({ type: 'ack', id: body.id, status: 'silent' }),
    );
    client.ws.ping();
    await once(client.ws, 'pong');
  }
  const { deliveries } = (await api('/v1/messages/' + body.id)).body;
  const skipped = deliveries.find((d) => d.device_id === mac.deviceId);
  const other = deliveries.find((d) => d.device_id === phone.deviceId);
  assert.equal(skipped.status, 'silent');
  assert.equal(skipped.silent, true);
  assert.equal(other.status, 'queued');
  assert.equal(other.silent, false);
});

test('legacy phones skip silent rows until upgrade, then sync history even past speech expiry', async (t) => {
  let clock = Date.now();
  const { api, pair, listen } = await setup(t, { now: () => clock });
  const mac = await pair(),
    phone = await pair();
  const desktop = listen(mac, modeHeaders(mac, 'mac-only'));
  const legacy = listen(phone);
  await desktop.next();
  await legacy.next();
  const first = await api('/v1/messages', { text: 'history', ttlSeconds: 1 });
  await api('/v1/messages', { text: 'targeted', deviceId: phone.deviceId });
  assert.equal((await legacy.next()).text, 'targeted');
  clock += 5000;
  const mobile = listen(phone, modeHeaders(phone, 'android'));
  await mobile.next();
  const msg = await mobile.next();
  assert.equal(msg.id, first.body.id);
  assert.equal(msg.silent, true);
  mobile.ws.send(JSON.stringify({ type: 'ack', id: msg.id, status: 'spoken' }));
  mobile.ws.ping();
  await once(mobile.ws, 'pong');
  const status = (await api('/v1/messages/' + msg.id)).body.deliveries;
  assert.equal(
    status.find((d) => d.device_id === phone.deviceId).status,
    'queued',
  );
});

test('pause holds speech, syncs silent history and resumes on the same socket', async (t) => {
  const { api, pair, listen } = await setup(t);
  const mac = await pair(),
    phone = await pair();
  const desktop = listen(mac, modeHeaders(mac, 'mac-only'));
  await desktop.next();
  const first = (await api('/v1/messages', { text: 'playing' })).body;
  assert.equal((await desktop.next()).id, first.id);
  desktop.ws.send(JSON.stringify({ type: 'mode', mode: 'away', paused: true }));
  desktop.ws.ping();
  await once(desktop.ws, 'pong');
  const second = (await api('/v1/messages', { text: 'phone' })).body;
  assert.equal(
    second.deliveries.find((d) => d.device_id === phone.deviceId).silent,
    false,
  );
  const copy = await desktop.next();
  assert.equal(copy.id, second.id);
  assert.equal(copy.silent, true);
  desktop.ws.send(
    JSON.stringify({ type: 'ack', id: copy.id, status: 'silent' }),
  );
  desktop.ws.send(
    JSON.stringify({ type: 'mode', mode: 'mac-only', paused: false }),
  );
  assert.equal((await desktop.next()).id, first.id);
  desktop.ws.terminate();
  await once(desktop.ws, 'close');
  const options = modeHeaders(mac, 'away');
  options.headers['X-Audio-Paused'] = 'true';
  const paused = listen(mac, options);
  await paused.next();
  const third = (await api('/v1/messages', { text: 'still paused' })).body;
  assert.equal((await paused.next()).id, third.id);
  paused.ws.send(
    JSON.stringify({ type: 'ack', id: third.id, status: 'silent' }),
  );
  paused.ws.send(JSON.stringify({ type: 'mode', mode: 'both', paused: false }));
  assert.equal((await paused.next()).id, first.id);
});

test('only the authorized phone controls the live Mac, with confirmed state and stale command rejection', async (t) => {
  const playback = {};
  const { api, pair, listen } = await setup(t, { playback });
  const mac = await pair(),
    phone = await pair(),
    stranger = await pair();
  playback.mac = mac.deviceId;
  playback.phone = phone.deviceId;
  function controller(device) {
    const options = modeHeaders(device, 'android');
    options.headers['X-Audio-Controls'] = '1';
    return listen(device, options);
  }
  const desktop = listen(mac, modeHeaders(mac, 'mac-only'));
  await desktop.next();
  const mobile = controller(phone);
  const other = controller(stranger);
  await mobile.next();
  await other.next();
  assert.deepEqual(await mobile.next(), {
    type: 'playback-state',
    online: false,
  });
  const revision = '00000000-0000-4000-8000-000000000001';
  const state = { revision, paused: false, macOnly: true, locked: false };
  desktop.ws.send(JSON.stringify({ type: 'mode', mode: 'mac-only', ...state }));
  const snapshot = { type: 'playback-state', online: true, ...state };
  assert.deepEqual(await mobile.next(), snapshot);
  const command = {
    type: 'set-playback',
    revision,
    control: 'paused',
    value: true,
  };
  other.ws.send(JSON.stringify({ ...command, control: 'macOnly' }));
  other.ws.ping();
  await once(other.ws, 'pong');
  for (const invalid of [
    { control: 'quit' },
    { revision: 'stale' },
    { value: 'false' },
  ]) {
    mobile.ws.send(JSON.stringify({ ...command, ...invalid }));
    assert.deepEqual(await mobile.next(), snapshot);
  }
  mobile.ws.send(JSON.stringify(command));
  assert.deepEqual(await desktop.next(), command);
  const before = (await api('/v1/devices')).body.devices.find(
    (d) => d.id === mac.deviceId,
  );
  assert.equal(before.mode, 'mac-only');
  const updated = {
    ...state,
    paused: true,
    revision: revision.replace(/1$/, '2'),
  };
  desktop.ws.send(JSON.stringify({ type: 'mode', mode: 'away', ...updated }));
  assert.deepEqual(await mobile.next(), { ...snapshot, ...updated });
  const again = controller(phone);
  await again.next();
  assert.deepEqual(await again.next(), { ...snapshot, ...updated });
  desktop.ws.terminate();
  assert.deepEqual(await again.next(), {
    type: 'playback-state',
    online: false,
  });
  const targeted = await api('/v1/messages', {
    deviceId: stranger.deviceId,
    text: 'only delivery frames',
  });
  assert.equal((await other.next()).id, targeted.body.id);
});

test('a Mac that shows its queue gets the number of audible messages behind the current one', async (t) => {
  let time = Date.now();
  const { api, pair, listen } = await setup(t, {
    now: () => time,
    heartbeatIntervalMs: 50,
  });
  const mac = await pair();
  const options = modeHeaders(mac, 'mac-only');
  options.headers['X-Audio-Queue'] = '1';
  const send = async (text, ttlSeconds) =>
    (await api('/v1/messages', { text, ttlSeconds })).body.id;
  let desktop = listen(mac, options);
  const ack = (id) =>
    desktop.ws.send(JSON.stringify({ type: 'ack', id, status: 'spoken' }));
  const queue = async (waiting) =>
    assert.deepEqual(await desktop.next(), { type: 'queue', waiting });
  assert.equal((await desktop.next()).type, 'ready');
  await queue(0);
  const first = await send('first', 300);
  assert.equal((await desktop.next()).id, first);
  const second = await send('second', 300);
  await queue(1);
  const third = await send('third', 300);
  await queue(2);
  await send('expires while waiting', 10);
  await queue(3);
  time += 11_000;
  await queue(2);
  ack(first);
  assert.equal((await desktop.next()).id, second);
  await queue(1);
  desktop.ws.terminate();
  await once(desktop.ws, 'close');
  desktop = listen(mac, options);
  assert.equal((await desktop.next()).type, 'ready');
  assert.equal((await desktop.next()).id, second);
  await queue(1);
  // Pausing returns the current message to the queue. New ones become history.
  desktop.ws.send(JSON.stringify({ type: 'mode', mode: 'away', paused: true }));
  await queue(2);
  const copy = await send('while paused', 300);
  assert.equal((await desktop.next()).id, copy);
  desktop.ws.send(JSON.stringify({ type: 'ack', id: copy, status: 'silent' }));
  desktop.ws.send(
    JSON.stringify({ type: 'mode', mode: 'mac-only', paused: false }),
  );
  assert.equal((await desktop.next()).id, second);
  await queue(1);
  ack(second);
  assert.equal((await desktop.next()).id, third);
  await queue(0);
});
