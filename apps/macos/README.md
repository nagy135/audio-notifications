# Audio Notifications for macOS

A native Swift app with a searchable message history. Opening a paired app starts listening to the existing
notification server's `/v1/listen` WebSocket. It plays Kokoro Sarah audio and falls
back to macOS English speech when generation or playback fails.

## Build and open

Requires macOS 13+, Apple's Command Line Tools with a macOS 14.2 or newer SDK, and Tailscale for the private server.
No Xcode project, Swift packages, or Node runtime are needed to run the app.

From the repository root, create a local signing identity once on each Mac, then build:

```sh
apps/macos/scripts/setup-signing.sh
npm run build:macos
open "apps/macos/build/Audio Notifications.app"
```

On first launch, enter a one-use pairing code and click **Pair & listen**.
Generate the code with the existing `audio-notify-toggle` helper's `pair-code` command.
The prefilled server is `https://nixpi.tail6650cb.ts.net:8444`.

If this Mac already has `~/.config/audio-notifications/client.json`, you can pair
before opening the app:

```sh
python3 apps/macos/scripts/pair.py
open "apps/macos/build/Audio Notifications.app"
```

The helper uses the local producer configuration to obtain a one-use code.
The app receives only that code, exchanges it for its own device token, and saves
the pairing in Keychain. Secrets stay out of command-line arguments and build
artifacts. Run the helper with the app closed. Each pairing creates a new server
device; revoke an old Mac entry with the admin API if you intentionally pair again.

Quit the running app and drag the built app into Applications to install it.

### Keeping Keychain access across builds

Use `npm run build:macos` for updates. The setup script creates a local code-signing
certificate and imports its non-exportable private key into your login Keychain.
Only the public certificate fingerprint goes in
`~/Library/Application Support/Audio Notifications/signing-identity`. This identity
is for local builds. Setup does not install a trusted root or change the pairing.

On the first signature, macOS may ask to let `codesign` use the imported key.
On the first launch after switching from ad-hoc signing, it may also ask to let
`AudioNotificationsPairing` read the saved pairing. Choose **Always Allow** on those
prompts if you want to remember each approval. Microphone and system audio
permissions are separate from Keychain access.

The app reads and writes the pairing through a small XPC service. Each checks
the other's identifier and signing certificate. macOS can tie Keychain approval
to the exact executable even with a local certificate. The build reuses the signed
service from the installed app or the last build while its sources are unchanged.
Changing the service or removing both copies may require fresh approval.

Keep the same certificate and private key. The build verifies the helper and app
and checks updates against the installed app’s signing requirement. If the
fingerprint file is lost, restore the original 40-character fingerprint from
`security find-identity -p codesigning`. A self-signed identity can appear under
matching identities without being trusted for distribution. If the key itself is
lost, a new identity will need fresh approval.

Run `apps/macos/scripts/test-signing.sh` to test two different signed binaries
against a temporary Keychain item. It leaves the actual pairing untouched.

## Automatic agent notifications

Opening Audio Notifications creates `~/.cache/audio-notify-toggle-enabled`. Quitting
removes it. The bundled helper also cleans up if the app crashes and restores the
marker if it is deleted while the app runs. Pausing playback, losing the connection
or minimizing the window leaves the marker in place. The command-line pairing
flow does not create it.

When the app is in the background, a 28 × 36 point waveform tab slides in at
the right edge of the primary display. Hover over the waveform to reveal the speaker and laptop buttons. Click the speaker to pause or resume listening without switching
apps. The crossed-out speaker stays the same and turns blue when listening is paused.
The paused waveform is orange with a white diagonal slash.
When **Mac only** is on, a blue laptop frame surrounds the waveform even while
paused, and the laptop button below the speaker turns blue. The same switch
appears next to Kokoro in the main window. The preference persists across launches.
Click the waveform itself to bring the listener forward, including when
minimized or hidden. The tab slides away when the app is active.

Hovering also slides out a chevron on the left of the waveform. Click it to minimize
the tab to a translucent 4 × 36 point strip, for example while watching a video. The
strip is mint while listening, blue when **Mac only** is on and orange when paused.
Hover over it to widen it, then click to restore the tab. The tab stays minimized
across app switches and launches. Notifications keep playing.

While hovered, the tab uses the private WindowServer connection property
`SetsCursorInBackground` to show a pointing hand without taking focus. If a
macOS update removes this option, the highlight and click still work.
Reduce Motion disables the slide.

## Controls and behavior

- **Pause listening / Resume listening** stops or resumes the listener. Command-Shift-P
  does the same. Every launch starts listening.
- On macOS 14.2 or newer, when another app uses an audio input, new alerts
  and replays wait and current speech pauses. Playback resumes about half a
  second after the last input stops. An app that keeps its microphone open
  can hold alerts even when muted. Expired alerts stay in history. If macOS
  cannot resume a paused utterance, it starts again. Audio Notifications
  reads Core Audio activity flags without accessing microphone samples.
  This works independently of **Mute other apps while speaking**.
- **Kokoro** enables the server voice; turn it off to use macOS speech directly.
- The sliders button opens connection settings. **Cancel** or the close button
  returns to notifications without changing the pairing.
- The title-bar close button, Dock Quit, or Command-Q stops playback and quits.
- History starts in **Project** on each launch. Use the picker beside search to switch
  to **Thread** or **Arrival**. Project and thread groups show the most recently
  active group first within each day. Arrival shows each message in receipt order,
  newest first. Click a group title to collapse its messages.
- Use Command-F to find a message, thread title, thread ID or project name.
  Search includes collapsed messages.
- Click the play button on the right of a message to replay it, or click the
  message text to open details. During replay, the play button changes to Stop.
  Replay works while paused or offline and leaves delivery receipts and history
  unchanged. Closing details or receiving a new notification stops replay.
- Network failures retry automatically with delays from one to thirty seconds.
  Wake from system sleep restarts the connection. Revocation or a replacement
  connection stops retries and displays an explanation.
- **Mac only** defaults to on. While unlocked, broadcasts play here and appear
  silently in Android history. Turn it off to play on both devices. Lock, pause
  or sleep to route new broadcasts to Android automatically. Unlocking restores
  the saved preference. Silent copies sync to Mac history without playing on
  reconnect. Leave the Android listener running. Explicit `deviceId` sends
  still play on the selected device.
- History copies are acknowledged after saving. Spoken receipts follow playback. The last 200 receipts are saved
  atomically under `~/Library/Application Support/Audio Notifications/` to suppress
  replay after reconnect or relaunch. The app skips expired messages and bounds
  playback to 150 seconds. Pause/quit during playback leaves the message queued.

Audio follows the Mac's current output and volume. Completion does not prove that
you heard it. This app does not keep the Mac awake: system sleep suspends listening,
and unexpired messages resume after wake. A crash between speech and saving its
receipt, receipt eviction, or pausing partway through speech can repeat a phrase.
Kokoro playback failure can also repeat a partly heard phrase through macOS speech.
No login launch is installed. macOS speech needs an available English voice.

## History and replay

Each Mac pairing keeps its own SQLite history in
`~/Library/Application Support/Audio Notifications/History-<device ID>/`.
Text is saved locally when a new message arrives, even if speech fails. It stays
there until you remove it. Quit the app before deleting that directory to clear
history and cached audio. The old Mac app saved only delivery receipts, so it
cannot supply earlier text. The phone's local history is separate.

Replay uses up to 32 MiB of recent, successfully played Kokoro audio. It uses
the built-in English voice when Kokoro is off or the original audio is missing
or unplayable. Replays never request a new recording from the server.

## Mute other apps while speaking

On macOS 14.2 or newer, switch on **Mute other apps while speaking** at the bottom
of the window. Allow system audio recording if prompted. This is opt-in because
[Core Audio process taps](https://developer.apple.com/documentation/coreaudio/capturing-system-audio-with-core-audio-taps)
use the system audio capture permission. The private tap excludes this app and
discards other apps’ audio immediately. It never saves or transmits that audio.

Muting applies to live playback and replay, including the built-in voice. It
doesn't change the system volume or pause media. Songs and videos advance during
speech and become audible at their current position. If the tap is unavailable
or permission is denied, speech can still play alongside other audio.

## Verify

```sh
npm run test:macos
```

The marker test uses Python 3 and a temporary directory. In a Mac login session,
run `npm run test:macos -- --ui` to also exercise the tab with a blank test window.

Tests compile the actual Swift listener and run it against an isolated instance of
the existing server and a mock Kokoro worker. Controlled speech output verifies
completion receipts, fallback, reconnect during playback, pause/resume, persisted
duplicate suppression, expiry, speech errors, receipt retention, history grouping,
replay, interruption and cache eviction. Tests do not
play audio, access the real Keychain, or contact the deployed server. Verify actual
audio separately by sending a message targeted to the Mac device. To check muting,
play music, enable the switch, replay a message, and check both natural completion
and **Stop replay** with Kokoro on and off.
