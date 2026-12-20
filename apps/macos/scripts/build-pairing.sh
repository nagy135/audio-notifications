#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app=$1
identity=$2
shift 2
id=local.audio-notifications.macos.pairing
flags=(-parse-as-library)
if [[ "${1:-}" == "--test" ]]; then
    id=local.audio-notifications.signing-test.pairing
    flags+=(-DPAIRING_TEST)
    shift
fi
relative="Contents/XPCServices/AudioNotificationsPairing.xpc"
service="$app/$relative"
mkdir -p "$app/Contents/XPCServices"
# A locally signed app's Keychain partition tracks its code hash. Reuse the
# exact signed reader, including across clean builds and Swift toolchain updates.
version=$(shasum -a 256 Pairing/{Info.plist,Protocol.swift,Service.swift} | shasum -a 256 | cut -d' ' -f1)
for previous in "$@"; do
    old="$previous/$relative"
    if [[ -d "$old" ]] && /usr/bin/codesign --verify --strict \
        -R="identifier \"$id\" and certificate leaf = H\"$identity\"" "$old" &&
        [[ "$(plutil -extract PairingSource raw "$old/Contents/Info.plist")" == "$version" ]]; then
        ditto "$old" "$service"
        echo "Reused signed pairing service"
        exit 0
    fi
done
mkdir -p "$service/Contents/MacOS"
info="$service/Contents/Info.plist"
cp Pairing/Info.plist "$info"
plutil -replace CFBundleIdentifier -string "$id" "$info"
plutil -insert PairingSource -string "$version" "$info"
plutil -insert PairingSigner -string "$identity" "$info"
if [[ "$id" == local.audio-notifications.signing-test.pairing ]]; then
    plutil -insert TestAccount -string "$(uuidgen)" "$info"
fi
xcrun swiftc "${flags[@]}" Pairing/{Protocol,Service}.swift \
    -target "$(uname -m)-apple-macosx13.0" -O -o "$service/Contents/MacOS/AudioNotificationsPairing"
/usr/bin/codesign --force --options runtime --sign "$identity" --identifier "$id" "$service"
