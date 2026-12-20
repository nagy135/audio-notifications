#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
identity=$(cat "$HOME/Library/Application Support/Audio Notifications/signing-identity")
[[ "$identity" =~ ^[[:xdigit:]]{40}$ ]]
work=$(mktemp -d)
account=$(uuidgen)
cleanup() {
    if [[ -e "$work/created" ]]; then
        "$work/original.app/Contents/MacOS/Probe" "$account" cleanup || echo "Test item cleanup failed" >&2
    fi
    rm -rf "$work"
}
trap cleanup EXIT
id=local.audio-notifications.signing-test
flags=(-DPAIRING_TEST)
for build in original updated; do
    app="$work/$build.app"
    mkdir -p "$app/Contents/MacOS"
    info="$app/Contents/Info.plist"
    cp Resources/Info.plist "$info"
    plutil -replace CFBundleIdentifier -string "$id" "$info"
    plutil -replace CFBundleExecutable -string Probe "$info"
    plutil -insert PairingSigner -string "$identity" "$info"
    xcrun swiftc -parse-as-library "${flags[@]}" Pairing/Protocol.swift Sources/Storage.swift \
        Tests/Signing.swift -o "$app/Contents/MacOS/Probe"
    scripts/build-pairing.sh "$app" "$identity" --test "$work/original.app"
    /usr/bin/codesign --force --options runtime --sign "$identity" --identifier "$id" "$app"
    /usr/bin/codesign --verify --deep --strict "$app"
    flags+=(-DUPDATE)
done
diff -rq "$work/original.app/Contents/XPCServices" "$work/updated.app/Contents/XPCServices"
"$work/original.app/Contents/MacOS/Probe" "$account"
touch "$work/created"
"$work/updated.app/Contents/MacOS/Probe" "$account"
echo "PASS: updated app read the original's test item without Keychain UI"

# Keep the expected bundle ID and the original signed service, but remove the caller's certificate.
ditto "$work/updated.app" "$work/impostor.app"
/usr/bin/codesign --force --options runtime --sign - --identifier "$id" "$work/impostor.app"
"$work/impostor.app/Contents/MacOS/Probe" "$account" unauthorized
echo "PASS: pairing service rejected a caller without the expected signature"
