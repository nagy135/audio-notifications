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
The prefilled server is `https://hetzner.tail6650cb.ts.net:8444`.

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

## Command line

The GUI and CLI ship in the same signed executable. Install the app in
`/Applications` and run the executable with `--cli` to try it immediately.

```sh
app="/Applications/Audio Notifications.app/Contents/MacOS/AudioNotifications"
"$app" --cli status
```

For the short command, link that executable once into a writable directory on
your PATH. On this Mac the directory is `/opt/homebrew/bin`. Replacing the app
at the same location updates both interfaces.

```sh
ln -s "$app" /opt/homebrew/bin/audio-notifications
audio-notifications --help
```

| Command after `audio-notifications` | Effect |
| --- | --- |
| `status` (default) | Read the running app or the saved switches if stopped |
| `start` / `quit` | Launch in the background or quit and wait for exit |
| `pause` / `resume` | Pause or resume automatic playback while staying connected |
| `mac-only on` / `mac-only off` | Choose Mac alone or both devices while unlocked |
| `kokoro on` / `kokoro off` | Choose the voice for subsequent playback |
| `mute-others on` / `mute-others off` | Control other apps' audio during speech |
| `edge-tab minimize` / `edge-tab restore` | Switch between the strip and the waveform |
| `edge-tab history` | Open or close the recent playouts beside the tab |
| `show` / `hide` | Show or hide the main window |
| `history 5` | Read the five newest messages. Default 10, maximum 100 |
| `replay latest` / `replay ID` / `stop-replay` | Play or stop a saved message |

Commands print JSON on success. Errors go to stderr with a nonzero exit code.
Only `start` opens a closed app. Routing, voice, muting and minimizing the edge tab
can also be set while closed. Pause ends on the next launch. `listening` means the
listener is enabled, while `connected` means the server has confirmed the
connection. `mode` reports the local routing choice when connected.
`muteOthers` is the preference and `mutingOthers` is the active audio tap.
`automaticNotifications` reports the app marker. A conversation may override it.

For remote use, run the same command through an existing SSH login as the
Mac user. For example, with `sensory` configured as your SSH host, run
`ssh sensory /opt/homebrew/bin/audio-notifications status`. Launching the GUI
requires a Mac desktop login. The command interface works with the server offline.

### How a command reaches the window

1. [The app entry point](Sources/AudioNotificationsApp.swift) checks
   [the command line](Sources/ControlCLI.swift) before starting AppKit.
   The name `audio-notifications` or the explicit flag `--cli` selects CLI
   mode. The same executable can run once as the GUI and again as a short-lived
   client. Each process has its own memory.
2. The GUI creates a [Unix domain socket](Sources/ControlSocket.swift) at
   `~/.cache/audio-notifications/control.sock`. The path is a local address.
   The directory is private to the user, and both ends verify the peer's user
   ID. Any process running as that user can control playback and request
   history. There is no network port or Accessibility permission involved.
3. For `audio-notifications mac-only on`, the client connects, sends
   `["mac-only","on"]` as JSON and closes its writing half of the connection.
   That tells the GUI the request is complete while leaving the reply path open.
4. The GUI reads the request on a background queue. On the main actor,
   [the command handler](Sources/Control.swift) sets the same
   [`Listener.macOnly` property](Sources/Listener.swift) as the **Mac only** button.
   SwiftUI observes the change, and the property's `didSet` saves the preference
   and publishes the new routing mode when connected.
5. The GUI returns a snapshot over the socket. The client prints it and exits.
   To see the shared state, open the window, run `audio-notifications status`,
   click **Mac only**, and run the command again. The PID stays the same.
   Changing the preference back from the CLI updates the window too.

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
paused, and the laptop button below the speaker turns blue. The preference
persists across launches.
Click the waveform itself to bring the listener forward, including when
minimized or hidden. The tab slides away when the app is active.

While this Mac is playing a notification or replay, an orange stop button slides
up above the waveform automatically. Click it to stop playback and skip queued
notifications, just like **Command-Option-Shift-M**. The button disappears when
playback pauses or ends. It stays hidden while the tab is minimized.

A yellow badge on the waveform's upper right corner counts the notifications waiting behind
the current one. It needs no hover, also shows beside the minimized strip and
disappears when nothing is waiting. While paused, it counts everything that will play
on resume. It needs a server that sends `queue` frames.

When the playing notification came from a T3 Code thread, a **T3** key appears to
the left of the stop button. Click it to open that thread in T3 Code. Speech
keeps playing.

Hovering also reveals a small history button above the waveform, or above the stop
button during playback. Click it to push the tab left and slide out a drawer with the
last five messages spoken on this Mac. Skipped messages and silent copies are only in
the full history. Click the play button beside a message to replay it, or rest the
pointer on its text to read all of it. The **T3** key opens the message's thread in
T3 Code. The history button becomes an X that stays
visible and closes the drawer. Opening the app or minimizing the tab also closes it.

`audio-notifications edge-tab history` opens and closes the same drawer without the
pointer. It works from the minimized strip, and hides the main window if that is in
front. On `sensory`, Keybind Launcher runs it on **Control-Option-Command-A**.

Hovering also slides out a chevron on the left of the waveform. Click it to minimize
the tab to a translucent 4 × 36 point strip, for example while watching a video. The
strip is mint while listening, blue when **Mac only** is on and orange when paused.
Hover over it to widen it, then click to restore the tab. The tab stays minimized
across app switches and launches. Notifications keep playing.

While hovered, the tab and its drawer use the private WindowServer connection property
`SetsCursorInBackground` to show a pointing hand without taking focus. If a
macOS update removes this option, the highlight and click still work.
Every button in the app shows the pointing hand. Reduce Motion disables the slide.

## Controls and behavior

The upper right of the window shows the same icons as the edge tab, with
labels underneath. Hover over **Status** for the connection, message count
and last playback voice. **Pause** changes to **Resume** when paused. The
**Mac only** button turns blue when enabled. **Skip** appears to the left
of **Status** during speech or replay and also skips queued notifications.

- Press **Command-Option-Shift-M** from any app to stop playback or replay and
  skip all notifications already queued for this Mac. Skipped messages stay in
  history. The shortcut leaves listening and routing unchanged, so new messages
  play normally. You can also choose **Skip Current and Queued Notifications**
  from the Audio Notifications menu.
- **Pause / Resume** or Command-Shift-P pauses automatic speech while keeping
  the WebSocket connected for history and remote control. The paired Android
  app can change this and **Mac only** from its message screen. Pause survives
  a network interruption and sleep. Every launch starts listening.
- On macOS 14.2 or newer, when another app uses an audio input, new alerts
  and replays wait and current speech pauses. Playback resumes about half a
  second after the last input stops. An app that keeps its microphone open
  can hold alerts even when muted. Expired alerts stay in history. If macOS
  cannot resume a paused utterance, it starts again. Audio Notifications
  checks that the app reports active input and has a running device on its
  input list. Background helpers reporting input without a device no longer
  hold up speech. This check reads Core Audio metadata only.
  This works independently of **Mute other apps while speaking**.
- Click the sliders in the title bar for playback settings. Turn off **Use Kokoro**
  to use macOS speech directly. Choose **Connection settings** to pair again
  or **Cancel** in the pairing sheet to keep the current pairing.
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
- Click the **T3** key on a message or in its details to open the thread in T3 Code.
  The app saves the thread's T3 Code environment with each message. Older messages
  get the key once their thread sends a new one. Messages from elsewhere have no key.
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

On macOS 14.2 or newer, click the sliders in the title bar and turn on
**Mute other apps while speaking**. Allow system audio recording if prompted. This is opt-in because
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

Run it in a Mac login session with Python 3 and Node. The marker, listener and edge tab
suites run side by side. The tab is drawn beyond the edge of every display, so nothing
appears on screen and the pointer can't disturb it. Compiled objects stay in
`apps/macos/build/test`, so later runs compile only what changed.

`npm run test:macos -- --screen` briefly shows the tab to check its place on the real
display and the system cursor.

Tests compile the actual Swift listener and run it against an isolated instance of
the existing server and a mock Kokoro worker. Controlled speech output verifies
completion receipts, fallback, reconnect during playback, pause/resume, persisted
duplicate suppression, expiry, speech errors, receipt retention, history grouping,
replay, interruption and cache eviction. Tests do not
play audio, access the real Keychain, or contact the deployed server. Verify actual
audio separately by sending a message targeted to the Mac device. To check muting,
play music, enable the switch, replay a message, and check both natural completion
and **Stop replay** with Kokoro on and off.
