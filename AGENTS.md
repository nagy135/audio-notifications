# Audio Notifications

## Install the macOS app after changing it

At the end of every turn that changes the macOS app (anything under `apps/macos/`
that ends up in the bundle), install the new build and restart the app without
asking. Otherwise Viktor keeps running the old version. Skip this for changes
limited to docs or tests. Delegates leave it to the parent agent.

1. Run `npm run test:macos`. Add `-- --ui` if the edge tab changed.
2. Build, quit the running app, replace the installed copy and start it again,
   from the repository root:

   ```sh
   (
     set -e
     npm run build:macos
     app="/Applications/Audio Notifications.app"
     running() { pgrep -u "$(id -u)" -f "^$app/Contents/MacOS/AudioNotifications" >/dev/null; }
     if running; then osascript -e 'quit app id "local.audio-notifications.macos"'; fi
     for _ in {1..50}; do running || break; sleep 0.2; done
     if running; then echo "App did not quit" >&2; exit 1; fi
     rm -rf "$app"
     ditto "apps/macos/build/Audio Notifications.app" "$app"
     codesign --verify --deep --strict "$app"
     open "$app"
   )
   ```

3. Check that the app runs from `/Applications` with a new PID and that
   `audio-notifications status` reports `connected` without warnings. Never run
   the binary inside the bundle for this: it starts a second copy of the app.
   Say in the reply that the new build is installed. If a step fails, report it.

Send any spoken summary after the restart. Quitting the app stops playback and
turns automatic notifications off until it is open again.

## Where the macOS app runs

The app runs only on Viktor's work Mac (`sensory`), from the checkout at
`~/Code/audio-notifications` on `main`. Push to `origin` on GitHub, then install
with the steps above. The server on Hetzner is deployed separately (see
`README.md`) and is unaffected by changes under `apps/macos/`.
