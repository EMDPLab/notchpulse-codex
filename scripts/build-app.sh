#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
BUILD_DIR="${NOTCHPULSE_BUILD_DIR:-$PWD/.build}"
options=(-c release --scratch-path "$BUILD_DIR" --force-resolved-versions)
if [[ -n "${NOTCHPULSE_ARCH:-}" ]]; then
    options+=(--arch "$NOTCHPULSE_ARCH")
fi
swift build "${options[@]}"
BIN="$(swift build "${options[@]}" --show-bin-path)"
OUT="$BUILD_DIR/NotchPulse.app"
STAGE=$(mktemp -d "$BUILD_DIR/pulse.XXXXXX")
trap 'rm -rf "$STAGE"' EXIT
BASE="$STAGE/NotchPulse.app/Contents"
mkdir -p "$BASE/MacOS" "$BASE/Helpers" "$BASE/Resources" "$STAGE/AppIcon.iconset"
cp "$BIN/NotchPulse" "$BASE/MacOS/"
cp "$BIN/sidepulse" "$BASE/Helpers/"
ditto "$BIN/Sparkle.framework" "$BASE/Frameworks/Sparkle.framework"
cp "$BUILD_DIR/artifacts/sparkle/Sparkle/LICENSE" "$BASE/Resources/Sparkle-LICENSE.txt"
cp Resources/Info.plist "$BASE/"
if [[ -n "${NOTCHPULSE_VERSION:-}" ]]; then
    plutil -replace CFBundleShortVersionString -string "$NOTCHPULSE_VERSION" "$BASE/Info.plist"
    plutil -replace CFBundleVersion -string "${NOTCHPULSE_BUILD_NUMBER:?}" "$BASE/Info.plist"
fi
plutil -lint "$BASE/Info.plist"
cp LICENSE "$BASE/Resources/LICENSE.txt"
swift scripts/icon.swift "$STAGE/AppIcon.iconset"
iconutil -c icns "$STAGE/AppIcon.iconset" -o "$BASE/Resources/AppIcon.icns"
codesign --force --sign - --identifier local.notchpulse.hook "$BASE/Helpers/sidepulse"
codesign --force --sign - "$STAGE/NotchPulse.app"
codesign --verify --deep --strict "$STAGE/NotchPulse.app"
if [[ -e "$OUT" ]]; then
    [[ "$(plutil -extract CFBundleIdentifier raw "$OUT/Contents/Info.plist")" == "local.notchpulse.indicator" ]] || exit 1
    mv "$OUT" "$STAGE/previous.app"
fi
mv "$STAGE/NotchPulse.app" "$OUT"
echo "$OUT"
