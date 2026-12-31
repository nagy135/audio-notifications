#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
TEST_DIR=$(mktemp -d /tmp/audio-macos.XXXXXXXX)
FIXTURE_PID=""
cleanup() {
    if [ -n "$FIXTURE_PID" ]; then
        kill "$FIXTURE_PID" 2>/dev/null || true
        wait "$FIXTURE_PID" 2>/dev/null || true
    fi
    rm -rf "$TEST_DIR"
}
trap cleanup EXIT
xcrun swiftc apps/macos/Helpers/ToggleMarker.swift -o "$TEST_DIR/ToggleMarker"
python3 apps/macos/Tests/test-marker.py "$TEST_DIR/ToggleMarker"
listener_sources=(apps/macos/Sources/{API,Storage,History,SpeechMute,SpeechPlayer,Listener,Control,ControlSocket,ControlCLI}.swift apps/macos/Pairing/Protocol.swift apps/macos/Tests/FakeSpeech.swift)
if [[ "${1:-}" == "--ui" ]]; then
    xcrun swiftc -parse-as-library "${listener_sources[@]}" apps/macos/Sources/{EdgeTab,HistoryView,ListenerControls,PlayoutDrawer,PointingHand}.swift apps/macos/Tests/EdgeTabTests.swift \
        -o "$TEST_DIR/edge-tab-tests"
    "$TEST_DIR/edge-tab-tests"
fi
xcrun swiftc -parse-as-library "${listener_sources[@]}" apps/macos/Tests/Integration.swift -o "$TEST_DIR/integration" \
    -target "$(uname -m)-apple-macosx13.0" -framework AVFoundation -framework Security
node apps/macos/Tests/fixture.mjs "$TEST_DIR/config.json" > "$TEST_DIR/fixture.log" 2>&1 &
FIXTURE_PID=$!
for attempt in {1..100}; do
    if [ -f "$TEST_DIR/config.json" ]; then break; fi
    if ! kill -0 "$FIXTURE_PID" 2>/dev/null; then cat "$TEST_DIR/fixture.log"; exit 1; fi
    sleep 0.05
done
"$TEST_DIR/integration" "$TEST_DIR/config.json" "$TEST_DIR/receipts"
