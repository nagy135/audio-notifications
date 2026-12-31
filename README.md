# Audio Notifications

Native macOS and Expo / React Native Android listeners with a persistent Node.js notification server. Agents POST text; paired devices read it aloud with Kokoro neural speech. The phone listens while its screen is locked. Each listener uses system speech when Kokoro cannot generate or play audio.

- `apps/mobile`: Expo SDK 55, React Native 0.83, a local Kotlin Expo module.
- `apps/macos`: native Swift app with a standard macOS window, automatic WebSocket listening on launch, Kokoro playback, and macOS speech fallback.
- `apps/server`: REST + WebSocket server, SQLite queue and delivery receipts.
- `apps/kokoro`: private CPU speech worker using the pinned Kokoro v1.0 float32 model and `kokoro-onnx` (float32 was faster than int8 on nixpi).
- `skills/audio-notify`: agent skill and Python REST client.
- `compose.yaml`: private Docker deployment on Hetzner.

## Install and listen

1. Install the signed APK and connect Tailscale on the phone.
2. Enter the one-use pairing code. The prefilled server is `https://hetzner.tail6650cb.ts.net:8444`.
3. Tap **Start listening** on the Messages screen and allow notifications. Open the gear for listener settings, including the battery optimization exemption and voice controls.
4. Under **Primary voice**, Kokoro is enabled by default with **Heart**. Tap **Choose Kokoro voice** for ten American/British English voices, then preview while listening. Choices persist and apply to the next message. Turn Kokoro off to always use Android speech.
5. Under **Android fallback voice**, tap **Choose Android voice** to browse and search the current Android speech engine’s available voices. Each voice shows its language and whether it needs internet. **Test selected voice** here deliberately tests Android speech. **Automatic** prefers an installed offline voice in your phone’s language (falling back to US English).
6. Set media volume, then lock the phone. The persistent notification includes a Stop action.

### Skip one notification on Android

In Android 1.6.0 or later, open **Listener settings → Enable Wave fin**.
Select **Audio Notifications** in Android settings and allow **Display over
other apps**. Return to the listener and use **Test voice** to try it.

While Kokoro or Android speech plays, tap the orange waveform on the right
edge to stop just that message. The listener stays on, the message stays in
history, and the next notification can play. Android can hide the overlay
on protected screens. To turn it off, open **Manage display over other apps**
and revoke the permission.

### Open the thread behind a notification

While a notification from a T3 Code thread plays, the widget gains a **T3** key
beside Stop on the Mac and beside the waveform on Android. It opens that thread
and leaves the speech running. Requires macOS 1.5.0 or Android 1.7.0 and a
server and helper that send `environmentId`.

| Platform | Link |
|---|---|
| Mac | `t3code://threads/<environmentId>/<threadId>` |
| Android | `https://app.t3.codes/threads/<environmentId>/<threadId>` |

Messages without an `environmentId` keep the plain widget. This includes older
messages, replays, voice tests and threads from outside T3 Code.

The server accepts history-only acknowledgements for audible deliveries
from Macs only. On Android a manual skip sends a terminal `failed` receipt
with the reason `Skipped by user`, so the sender can distinguish it from
a speech error.

### Moving from nixpi

The new server has a separate pairing database. Update the producer URL in
`~/.config/audio-notifications/client.json` before generating codes. Each device
needs its own one-use code. On Android 1.4.1, the pairing form opens for old
nixpi pairings. On earlier versions, stop listening, open **Listener settings**
→ **Change pairing**, and enter the new address above. Pair and start listening
again. Keep app data to retain history. For macOS, close the app and use the
pairing helper below. Mac history is stored per device ID, so copy the old
`History-<id>` directory to the new ID before reopening if migrating history.

## Mac only and automatic handoff

On macOS, **Mac only** is on by default. Click the laptop in the upper right of the window or hover over the right-edge waveform and click the laptop below the speaker. Blue means enabled. Leave the Android listener running.

| State when a broadcast arrives | Mac | Android |
|---|---|---|
| Unlocked, Mac only on | Speaks | History |
| Unlocked, Mac only off | Speaks | Speaks |
| Mac locked, paused, asleep or disconnected | History | Speaks |

Unlocking restores the saved preference. Each message keeps its original route, including on reconnect. Both apps save history and support manual replay. An explicit device target bypasses this routing. Quitting the Mac app still disables automatic skill sends. Keep it open when leaving the desk.

Press **Command-Option-Shift-M** anywhere while the Mac app is running to stop playback and skip this Mac's queue. The server includes `createdAt` (Unix milliseconds) in each message frame. The Mac saves messages created through the keypress to history and acknowledges them as `silent`. Other devices and future messages keep their normal routing.

Android 1.3.0 accepts silent copies. The server holds them for older clients until upgrade or normal message cleanup, so an older APK cannot speak a silent copy. After installing, check that listening is running.

### Control Mac playback from Android

Android 1.5.0 shows **Pause / Resume** and **Mac only** above the message history.
Start the Android listener and keep the Mac app open. Blue means the control is
active. Pause sends new broadcasts to Android while the Mac continues to receive
history and control changes over the same socket. Interrupted Mac speech starts
again on resume if it has not expired. Changing **Mac only** while paused or
locked sets the route for when the Mac resumes and unlocks.

The phone shows the Mac's confirmed settings, including changes made from the
Mac window, edge tab, keyboard or CLI. The controls are disabled when disconnected.
Changes made offline on the Mac sync when it reconnects. Phone commands are never
queued for later. Android's **Stop listening** still stops the phone service.

For deployment, run the notification helper's `devices` command and put the
paired device IDs in `PLAYBACK_MAC_ID` and `PLAYBACK_PHONE_ID` in the server's
`.env`. Recreate the server container after changing either value. Both IDs are
required for remote control. Update the corresponding ID if you pair a replacement
installation. Install the server update before upgrading the apps.

## Android message history

Both apps open in **Project** on each launch. Switch to **Thread** to see a conversation with its project underneath, or **Arrival** for an ungrouped feed, newest first. Day headings use the local receipt date. Projects and threads are ordered by latest activity within each day. Tap a group heading to collapse it, tap a message for its full text and ID, or search by project name, thread title, message text or thread ID.

Older messages without project data inherit it from another message with the same thread ID when available. Otherwise they appear under **No project**. Messages without thread metadata remain separate in Thread view.

Tap **Replay** in the message drawer to hear it again, even with listening stopped. Tap **Stop replay** or close the drawer to stop. Incoming notifications take priority. Replay requests transient audio focus and leaves history and delivery receipts unchanged.

The app keeps up to 32 MiB of recent Kokoro recordings in its private Android cache. When Kokoro is enabled, Replay uses the original recording if available. Older messages, cleared recordings and messages without Kokoro audio use the selected Android voice. An installed offline voice lets you replay saved text without a network connection.

The listener saves incoming messages in an app-private SQLite database before speech completes. Replay uses the same message ID, so reconnects do not add another copy. Local voice tests are excluded. History stays on this installation until app data is cleared or the app is uninstalled, independently of server expiry. Upgrading imports the previous last spoken message if available, excluding the fixed voice test. Earlier messages cannot be reconstructed from receipts.

Use **Android voice settings** to install voices or change the system speech engine, then return to the app to refresh the list. After changing engines, stop and start listening. If a saved voice is removed or belongs to another engine, the app falls back to automatic selection until that voice is available again or you choose another.

The listener, WebSocket and Android TextToSpeech engine run in a native foreground service, independent of the React screen / JS runtime. A bounded, periodically renewed partial wake lock and the requested battery exemption allow network processing with the screen off. Android's `specialUse` foreground service type describes the continuous user-started spoken notification listener and avoids data-sync service time limits. This is a personally distributed APK, not a Play Store submission.

Android can still stop apps: force-stop, the system's Stop control, reboot, or aggressive manufacturer battery policies require reopening and starting again. Set Tailscale to unrestricted battery use as well if its VPN sleeps. No boot auto-start is installed. Listening consumes more battery than push notifications. Speech follows media volume/output (including Bluetooth); muted media waits until unmuted or expiry. A local offline TTS voice is preferred; install one in Voice settings if needed. Do Not Disturb/device policies may still suppress audio.

Kokoro runs on Hetzner without a third-party speech API. The phone always receives the original message text, then requests authenticated WAV audio for that message and its selected voice. When two listeners request different voices, the second waits for the first to finish generating audio. Matching text and voice share a single recording.

The server allows 30 seconds in the queue and another 30 seconds for synthesis. Android 1.2.3 and macOS 1.1.1 allow 65 seconds including transfer, up to message expiry. Earlier versions allow 35 seconds total and may still switch to local speech on longer waits. A timeout, failed request, invalid audio or playback error triggers local speech. A message that expires before playback is skipped.

Audio focus and playback completion still control delivery receipts. **Last playback** shows whether Kokoro or Android was used. Kokoro can work without an installed Android voice, but fallback then requires installing one. A failed primary playback can repeat a partially heard phrase through Android.

The initial Kokoro collection supports English. For other languages, turn off Kokoro and choose an appropriate Android voice. Kokoro requires the private server connection; Android fallback works locally for messages already received by the phone. It cannot receive new server messages without a network connection.

## Develop and build locally

For the Mac app, run `apps/macos/scripts/setup-signing.sh` once per Mac. Build with `npm run build:macos`, then open
`apps/macos/build/Audio Notifications.app`. Enter a one-use pairing code on first
launch, or use `python3 apps/macos/scripts/pair.py` with the existing local producer
config before opening it. Future launches listen automatically. The same executable
provides [command-line control](apps/macos/README.md#command-line) locally or over SSH. See
[the macOS README](apps/macos/README.md) for controls, installation, and
`npm run test:macos`. The Mac and phone have separate device credentials; broadcasts
reach both, while `deviceId` selects one.

Node 22.13+ (Node 24 LTS recommended), npm, JDK 17, Android SDK 36 and build-tools 36.0.0.

```sh
npm ci
npm test
npm test --workspace @audio-notifications/mobile
npm run format:check
npm run typecheck
npm exec --workspace @audio-notifications/mobile -- eslint .
npm run build:apk
```

`build:apk` prebuilds Android through Expo, signs a standalone release APK with the JS bundle included, and writes `artifacts/audio-notifications-<app-version>.apk`. No Metro/EAS connection is needed. ARM64 and ARMv7 are included; override `AUDIO_ABIS` for other architectures. The release signing key and password are generated once under `~/.config/audio-notifications/` and never committed. Back them up to keep installing upgrades over the same app. Increase Android `versionCode` and app version for subsequent releases. Use `AUDIO_SIGNING_DIR`, `JAVA_HOME`, and `ANDROID_HOME` to override local paths (Linux requires JAVA_HOME and ANDROID_HOME).

Custom native code lives in `apps/mobile/modules/audio-listener`; generated `android/` and `ios/` are ignored. This app requires a native build, not Expo Go. Credentials are encrypted with Android Keystore; Android backup is disabled. The APK contains only the tailnet server URL, no server/phone tokens.

## Server and deployment

The server uses `src/server.js` to wire together focused modules: `http/` handles
JSON requests and routing, `services/` owns pairing and message operations,
`realtime/` manages WebSocket delivery and acknowledgements, `storage/` owns the
SQLite schema and transactions, and `lib/` contains authentication, errors, and
rate limiting. `src/index.js` remains the process entry point.

Run `npm run format` to format the server source, tests, and package configuration
with Prettier, or `npm run format:check` to check formatting without changing files.

```sh
cp .env.example .env
# Set API_TOKEN to a cryptographically random secret of at least 32 characters.
docker compose up -d --build
sudo tailscale serve --bg --https=8444 http://127.0.0.1:8787
```

On Hetzner, use the root-owned checkout at `/var/lib/audio-notifications` on
`main`. The two systemd units in `nix-hosts` manage Compose and Tailscale Serve.
For updates, pull main, run `docker compose build`, then
`systemctl restart audio-notifications`. The unit sets `AUDIO_HOST_PORT=18787`
because another service uses the example's default port 8787. Keep the API
on loopback and expose HTTPS/WSS only over Tailscale on port 8444.

SQLite lives in the `audio-data` Docker volume; preserve this volume on upgrades. The container restarts unless stopped and has a health check. Use `docker compose logs --tail=100 server` and `docker compose ps` for diagnostics. Back up SQLite using its online backup API or stop the container before copying the database and WAL files.

Connection events are logged as JSON with timestamps: `ws_attempt`, `ws_connected`,
`ws_rejected`, `ws_disconnected`, `ws_error`, `ws_transport_error`, `ws_timeout`,
`ws_replaced`, and `ws_revoked`. A connection ID ties an attempt to its lifecycle;
authenticated events include the device ID. Rejections include the HTTP status and
reason; disconnects include the close code, reason and duration. Pairing successes
and failures are logged too. Tokens, pairing codes, message text and URL queries
are excluded. Follow these logs with `docker compose logs -f --tail=100 server`.

If the phone cycles between Connecting and Reconnecting, open
`https://hetzner.tail6650cb.ts.net:8444/health` in its browser. It should return
`{"ok":true}`. If it cannot load, check the phone's Tailscale VPN, excluded apps,
Android Private DNS and any competing VPN, then reconnect Tailscale. DNS, routing
and TLS failures happen before reaching Node and cannot appear in the server's
connection logs; inspect Tailscale's logs with `journalctl -u tailscaled` as well.
If the phone appears connected and responds to pings but names still time out,
force-stop Tailscale in Android app settings, reopen it and reconnect; an
[upstream Android DNS stall report](https://github.com/tailscale/tailscale/issues/21155)
describes recovery requiring a process restart rather than a VPN toggle.
The Android listener keeps the last connection error and timestamp visible across
retries and app restarts, clearing it after a successful connection. Each handshake
is limited to 30 seconds. With an attached phone, native diagnostics are available
using `adb logcat -s AudioListener` (attempts, failures and retry delays).

The signed Android 1.1.1 release includes these diagnostics (version code 3).
Validation passed 15 server integration tests, TypeScript, ESLint, macOS integration
checks, native release compilation and APK signature verification. Physical phone
connection recovery still needs checking. APK SHA-256:
`13226a4c711d45c5357a9ec5bd4a3be75180b7e16e38a68a216c4ce7cccdfbbb`.

The producer/admin bearer token is in the deployment's `.env`. Agent config on each authorized host is `~/.config/audio-notifications/client.json` with mode 600:

```json
{"url":"https://hetzner.tail6650cb.ts.net:8444","token":"YOUR_API_TOKEN"}
```

Install the skill directory into `~/.codex/skills/audio-notify`. Its `scripts/notify.py` helper can create a pairing code, list devices, send a message, and wait for playback receipts. Device tokens cannot send messages or administer the service. Pair codes are single use, valid seven days, and rate limited. Only credential hashes are stored in SQLite. Never put producer credentials in an APK or public relay upload.

The `kokoro` container has no published port. Its model assets are checksum-verified during image build, and the service is limited to two CPUs, 1.2 GB RAM and one synthesis job at a time. The server processes distinct jobs in arrival order, shares queued and running work, and caches up to 32 MB of audio in memory for two minutes. The synthesis queue lives in memory. The separate notification queue persists in SQLite. Credentials and notification text are not written to speech logs. Model warm-up or failure never prevents the notification server from starting. Leave `KOKORO_URL` unset when running Node alone to retain Android-only operation.

Run worker tests after building its image:

```sh
docker build -f apps/kokoro/Dockerfile -t audio-kokoro:test .
docker run --rm -e PYTHONPATH=/app -v "$PWD/apps/kokoro/test_worker.py:/tests/test_worker.py:ro" audio-kokoro:test python -m unittest discover -s /tests
```

Model/runtime sources: [Kokoro model and voices](https://huggingface.co/hexgrad/Kokoro-82M), [kokoro-onnx](https://github.com/thewh1teagle/kokoro-onnx). The model weights are Apache 2.0; the wrapper is MIT. Runtime dependencies retain their respective licenses.

## REST contract

Producer/admin routes require the producer bearer token. `/v1/pair` is unauthenticated; `/v1/listen`, `/v1/voices` and `/v1/speech` require a paired device bearer token.

| Method | Route | Body / result |
|---|---|---|
| GET | `/health` | Unauthenticated liveness |
| POST | `/v1/pairing` | `{}` → single-use code |
| POST | `/v1/pair` | `{code,name}` → deviceId + device token |
| GET | `/v1/devices` | Paired devices and active connection flags |
| DELETE | `/v1/devices/:id` | Revoke device and disconnect it |
| POST | `/v1/messages` | `{text,ttlSeconds?,deviceId?,threadId?,threadTitle?,environmentId?,projectId?,projectName?}` → 202 + id and per-device receipts |
| GET | `/v1/messages/:id` | Message and per-device delivery statuses |
| WS | `/v1/listen` | One queued message at a time; phone acknowledges TTS completion |
| GET | `/v1/voices` | Kokoro availability and voice choices (device credential) |
| POST | `/v1/speech` | `{messageId,voice?}` → WAV for that device’s unexpired queued message; `{preview:true,voice?}` speaks a fixed preview sentence |

Send `projectName` (1–160 characters, single line) to group by project. Include a stable `projectId` (same format as thread IDs) when available to distinguish projects with the same name. The server delivers these as metadata only. The command-line helper accepts `--project-name` and `--project-id`.

Send `threadId` and `threadTitle` together or omit both. Reuse a stable conversation ID (1–128 ASCII letters, digits, dots, underscores, colons or hyphens) and a single-line title (1–80 characters). The server includes both fields in message status and WebSocket deliveries. Only `text` is spoken. An optional `environmentId` (same format, requires `threadId`) names the T3 Code environment and enables the T3 key. The helper accepts `--environment-id` and uses `T3CODE_THREAD_ID` or `CODEX_THREAD_ID` when given a title without an explicit ID.

```sh
python3 skills/audio-notify/scripts/notify.py send 'Tests passed.' --thread-id build-42 --thread-title 'Android build'
```

Text is 1–2000 characters. Default TTL is 300 seconds; range 1–86400. Without deviceId, sends to all currently paired devices (409 if none). Newly paired devices do not receive previous broadcasts. `Idempotency-Key` prevents duplicate POSTs, with 409 for a reused key with different payload. Receipts and keys are retained seven days after expiry. Offline queues survive restarts; unexpired messages replay on reconnect. Delivery states are `queued`, `spoken`, `silent`, `failed`, `expired`. Each receipt includes a boolean `silent`. For a history copy, `queued` means pending sync and status `silent` confirms storage. Speech expires at the TTL. Silent history can still sync until normal cleanup seven days after expiry.

Listeners send `X-Audio-Mode` on WebSocket upgrade. Android sends `android`. The Mac sends `mac-only`, `both` or `away` and sends a frame such as `{"type":"mode","mode":"away"}` when availability changes. Only the Mac identity persists. Its exclusive mode ends on disconnect. The server records the routing decision per delivery and includes `silent` in the message frame. Clients acknowledge silent copies after saving history, without requesting speech or taking audio focus.

The Mac includes `paused`, `macOnly`, `locked` and a fresh `revision` in each
`mode` frame and sends `X-Audio-Paused: true` when reconnecting paused. The
configured phone opts into `playback-state` frames with `X-Audio-Controls: 1`.
It can send `set-playback` with that revision, a `control` of `paused` or
`macOnly`, and a boolean `value`. The server and Mac reject stale revisions.
Only the Mac publishes the resulting mode. No producer token is needed.

Deliveries go out one at a time. A listener that connects with `X-Audio-Queue: 1`
also gets `{"type":"queue","waiting":2}` whenever the number of audible messages
behind the current one changes. The Mac app shows it on the edge tab.

The phone durably remembers its last 200 playback acknowledgements to avoid replay after a connection drop. Delivery is at least once: a process crash after speech but before persisting the receipt, an audio-focus interruption, or receipt eviction can cause a repeated phrase. Expiry is checked before speech starts, so an already-speaking message may finish after expiry. TTS completion does not prove the user heard the message.

## Validation

Server integration tests cover auth, one-time pairing, separate producer/device permissions, validation, ordered delivery, idempotency conflicts, acknowledgement, reconnect replay, expiry, targeting, revocation, and SQLite persistence. For real phone acceptance, test a REST send while locked, while another app is focused, after a network interruption, and after 15+ minutes idle. Manufacturer-specific battery behavior must be checked on the actual phone.

Implementation references: [Expo local modules](https://docs.expo.dev/modules/get-started/), [Android foreground service types](https://developer.android.com/develop/background-work/services/fgs/service-types), [Android Doze exemptions](https://developer.android.com/training/monitoring-device-state/doze-standby).

### Verified release (2026-09-23)

The signed ARM64/ARMv7 release APK was installed and exercised on an Android 16 (API 36) ARM64 emulator using an offline eSpeak NG engine. Pairing, notification permission, battery exemption, foreground speech, screen-off speech (`mWakefulness=Asleep`), forced Doze (`mState=IDLE`), and recovery of queued messages after loss of all network connectivity passed with actual TTS completion receipts from the native service. The app did not need to be reopened for reconnect delivery. This does not substitute for a long-idle test on the user's physical phone/OEM firmware.

Five server integration tests, TypeScript, ESLint, 20 Expo Doctor checks, release APK signature verification, and the deployed HTTPS/WSS protocol smoke test passed. Release APK SHA-256: `7e7d7e472c071487a2738ed89b83ddf51720422ec2714c3273d0746d67a6c18a`.

### Voice picker update (2026-09-23)

The updated signed release passed TypeScript, ESLint, native compilation and APK signature verification. An Android 16 ARM64 emulator with eSpeak detected 133 available voices. Manual checks covered the missing-engine error, search, selection, persistence after force-stop/relaunch, changing voices while listening, preview completion, and a missing saved voice falling back to automatic speech. These speech checks used local previews without pairing the emulator to the notification server. APK SHA-256: `4d1deb3e166cb247c60ff9e1d77c6b6bc75ad2a9b1ebb082bc2406844b5edce8`.

### Kokoro release 1.1.0 (2026-09-23)

The signed APK passed TypeScript, ESLint, native compilation, signature verification, and installation over the previous version with its pairing and selected voice retained. Twelve server tests and four worker tests passed. An Android 16 ARM64 emulator confirmed Kokoro previews, actual notification playback and spoken receipts, screen-off delivery, Kokoro playback with the Android engine disabled, and automatic Android fallback after a speech request failed. The deployed HTTPS/WSS protocol smoke test also passed.

On nixpi, the float32 model generated a 5.8-second speech sample in 8.6 seconds using two CPU cores, compared with 13.8 seconds for the int8 model. The deployed worker uses float32. APK SHA-256: `0f7d2b3894a7cfaf19625e2cbd4d8160fe756bcb21cf72d1534eff6cceb8f284`.
