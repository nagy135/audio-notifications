#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
CACHE=apps/macos/build/test
mkdir -p "$CACHE"
# One run at a time per checkout. Runs share the compiled objects.
if [[ -z "${AUDIO_TEST_LOCKED:-}" ]]; then
    AUDIO_TEST_LOCKED=1 exec lockf -k "$CACHE/lock" "$0" "$@"
fi
TEST_DIR=$(mktemp -d /tmp/audio-macos.XXXXXXXX)
cleanup() {
    local pids
    pids=$(jobs -p)
    if [[ -n "$pids" ]]; then kill $pids 2>/dev/null || true; wait 2>/dev/null || true; fi
    rm -rf "$TEST_DIR"
}
trap cleanup EXIT

# Recompile only what changed since the last run, on several cores.
sources=(apps/macos/Sources/{API,Storage,History,SpeechMute,SpeechPlayer,Listener,Control,ControlSocket,ControlCLI,EdgeTab,HistoryView,ListenerControls,PlayoutDrawer,PointingHand}.swift
    apps/macos/Pairing/Protocol.swift apps/macos/Tests/{FakeSpeech,Integration,EdgeTabTests,ScreenTests,TestMain}.swift)
{
    printf '{"": {"swift-dependencies": "%s/module.swiftdeps"}' "$CACHE"
    for source in "${sources[@]}"; do
        name=$(basename "$source" .swift)
        printf ',\n"%s": {"object": "%s/%s.o", "swift-dependencies": "%s/%s.swiftdeps"}' \
            "$source" "$CACHE" "$name" "$CACHE" "$name"
    done
    echo '}'
} > "$CACHE/files.json"
if [[ apps/macos/Helpers/ToggleMarker.swift -nt "$CACHE/ToggleMarker" ]]; then
    xcrun swiftc apps/macos/Helpers/ToggleMarker.swift -o "$CACHE/ToggleMarker" &
fi
xcrun swiftc -j "$(sysctl -n hw.logicalcpu)" -incremental -output-file-map "$CACHE/files.json" \
    -module-name AudioTests -emit-executable \
    -parse-as-library "${sources[@]}" -o "$CACHE/tests" -target "$(uname -m)-apple-macosx13.0"
wait
# A later build must not replace a binary that is still running.
cp "$CACHE/tests" "$TEST_DIR/tests"

if [[ "${1:-}" == "--screen" ]]; then
    "$TEST_DIR/tests" screen
    exit
fi

listener() {
    node apps/macos/Tests/fixture.mjs "$TEST_DIR/config.json" > "$TEST_DIR/fixture.log" 2>&1 &
    local fixture=$! code=0
    for _ in {1..500}; do
        if [[ -f "$TEST_DIR/config.json" ]] || ! kill -0 "$fixture" 2>/dev/null; then break; fi
        sleep 0.01
    done
    "$TEST_DIR/tests" listener "$TEST_DIR/config.json" "$TEST_DIR/receipts" || code=$?
    if [[ $code != 0 ]]; then tail -20 "$TEST_DIR/fixture.log"; fi
    kill "$fixture" 2>/dev/null || true
    return "$code"
}
# The suites share nothing, so run them side by side and print each one's output whole.
python3 apps/macos/Tests/test-marker.py "$CACHE/ToggleMarker" > "$TEST_DIR/marker.log" 2>&1 & marker=$!
"$TEST_DIR/tests" tab > "$TEST_DIR/tab.log" 2>&1 & tab=$!
listener > "$TEST_DIR/listener.log" 2>&1 & listener=$!
failed=0
for suite in marker tab listener; do
    code=0
    wait "${!suite}" || code=$?
    cat "$TEST_DIR/$suite.log"
    if [[ $code != 0 ]]; then echo "FAILED: $suite (exit $code)" >&2; failed=1; fi
done
exit "$failed"
