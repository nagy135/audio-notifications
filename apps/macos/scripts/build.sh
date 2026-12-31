#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

PIN="$HOME/Library/Application Support/Audio Notifications/signing-identity"
INSTALLED="/Applications/Audio Notifications.app"
IDENTIFIER=local.audio-notifications.macos
if [[ ! -f "$PIN" ]]; then
    echo "Missing signing identity. For first-time setup run apps/macos/scripts/setup-signing.sh." >&2
    exit 1
fi
IDENTITY=$(cat "$PIN")
if [[ ! "$IDENTITY" =~ ^[[:xdigit:]]{40}$ ]]; then
    echo "Invalid signing certificate fingerprint in $PIN" >&2
    exit 1
fi

# Stage a complete bundle so a failed signature never replaces a good build.
mkdir -p build
STAGE=$(mktemp -d "$PWD/build/compile.XXXXXXXX")
trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/Audio Notifications.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
xcrun swiftc Helpers/ToggleMarker.swift -o "$APP/Contents/MacOS/ToggleMarker" \
    -target "$(uname -m)-apple-macosx13.0" -O & marker=$!
xcrun swift scripts/make-icon.swift "$STAGE" & icon=$!
# swiftc compiles one file at a time unless told otherwise.
xcrun swiftc -j "$(sysctl -n hw.logicalcpu)" -parse-as-library Sources/*.swift Pairing/Protocol.swift \
    -o "$APP/Contents/MacOS/AudioNotifications" \
    -target "$(uname -m)-apple-macosx13.0" \
    -framework AppKit -framework SwiftUI -framework AVFoundation -framework Security -O
cp Resources/Info.plist "$APP/Contents/Info.plist"
plutil -insert PairingSigner -string "$IDENTITY" "$APP/Contents/Info.plist"
wait "$marker"
wait "$icon"
iconutil -c icns "$STAGE/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns"

scripts/build-pairing.sh "$APP" "$IDENTITY" "$INSTALLED" "$PWD/build/Audio Notifications.app"
/usr/bin/codesign --force --options runtime --sign "$IDENTITY" --identifier "$IDENTIFIER.marker" "$APP/Contents/MacOS/ToggleMarker"
/usr/bin/codesign --force --options runtime --sign "$IDENTITY" --identifier "$IDENTIFIER" "$APP"
/usr/bin/codesign --verify --deep --strict "$APP"

# The first certificate replaces an ad-hoc build. All subsequent updates must
# satisfy the installed app's requirement, including its signing certificate.
if [[ -d "$INSTALLED" ]]; then
    info=$(/usr/bin/codesign -dvv "$INSTALLED" 2>&1)
    if ! grep -qx 'Signature=adhoc' <<< "$info"; then
        requirement=$(/usr/bin/codesign -d -r- "$INSTALLED" 2>&1 | sed -En 's/^(# )?designated => //p')
        if [[ -z "$requirement" ]] || ! /usr/bin/codesign --verify --strict -R="$requirement" "$APP"; then
            echo "Signing identity changed. Restore the original certificate and fingerprint." >&2
            exit 1
        fi
    fi
fi
if [[ -d "build/Audio Notifications.app" ]]; then
    mv "build/Audio Notifications.app" "$STAGE/previous.app"
fi
if ! mv "$APP" build/; then
    if [[ -d "$STAGE/previous.app" ]]; then mv "$STAGE/previous.app" "build/Audio Notifications.app"; fi
    exit 1
fi
echo "Built $PWD/build/Audio Notifications.app"
