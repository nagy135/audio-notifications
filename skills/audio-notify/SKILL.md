---
name: audio-notify
description: Send a short spoken notification to Viktor's paired Android phone through the private Hetzner audio notification server. Use when asked to notify Viktor aloud or when he explicitly requests a spoken completion update.
---

# Audio Notify

Send only the notification the user requested. Broadcast normally. The Mac controls automatic playback. Use `--device` only for an explicitly targeted send. Prefer one or two short sentences; omit credentials and unnecessarily sensitive content.

The server is `https://hetzner.tail6650cb.ts.net:8444` (Tailscale required). The phone must be paired, listening, and reachable. Agent credentials live in `~/.config/audio-notifications/client.json` on the Mac and nixpi; never print them or embed them in source/APKs.

Group every spoken update by conversation. Use the same thread ID and short, descriptive title for progress updates, completions, later turns and retries. Keep both in continuation summaries. The title appears above the messages on Android and is never read aloud. Choose a stable task name such as "Android build" (one line, at most 80 characters), omitting secrets and private details. Keep the notification text itself unchanged.

When available, pass the owning project's display name with `--project-name` and stable identifier with `--project-id`. Omit unknown metadata. Do not send workspace paths.

Pass `--thread-title` on every send. The helper uses `T3CODE_THREAD_ID` or, if absent, `CODEX_THREAD_ID`. If neither is available, pass `--thread-id` with the current conversation ID. If the host exposes no suitable ID, generate one UUID once and reuse it for that conversation. IDs accept 1–128 ASCII letters, digits, dots, underscores, colons or hyphens. Never reuse a thread ID across independent conversations. Each distinct message still gets its own idempotency key.

Use the bundled helper (Python 3, standard library only):

```sh
python3 scripts/notify.py send 'The build is finished and the tests passed.' --thread-title 'Android build' --wait 30
python3 scripts/notify.py devices
python3 scripts/notify.py status MESSAGE_ID
```

Resolve `scripts/notify.py` relative to this skill folder. `send` accepts `--device DEVICE_ID`, `--ttl 300`, and `--key UNIQUE_REQUEST_ID`. It generates an idempotency key if omitted and prints it before sending. Reuse that key and the same payload after an uncertain timeout; do not blindly send a new request that might speak twice. Keys/receipts are retained seven days after message expiry.

A `202` response means the server queued the message. Only `spoken` confirms playback completion. A `silent` receipt confirms a history copy. A queued copy with `silent: true` still awaits history sync and never plays automatically. The helper's `--wait` waits for audible recipients and accepts silent copies without waiting for offline history sync. It exits 2 on failure, expiry or pending audible playback at timeout. A skipped send exits 0 without a delivery receipt. Speech expires after five minutes by default.

REST equivalent:

- `POST /v1/messages`, `Authorization: Bearer API_TOKEN`, `Content-Type: application/json`, `Idempotency-Key: unique-key`.
- JSON: `{"text":"Your message","ttlSeconds":300,"threadId":"CURRENT_THREAD_ID","threadTitle":"Android build"}`; optional `deviceId` targets one paired device.
- `GET /v1/messages/:id` returns per-device receipts.
- `GET /v1/devices` lists paired devices and connection state.

For pairing, run `python3 scripts/notify.py pair-code`. It creates a one-use code valid seven days; give that code to the user to enter in the app's pairing settings. Pairing a replacement installation creates a new device; remove obsolete devices only when requested with authenticated `DELETE /v1/devices/:id`.
