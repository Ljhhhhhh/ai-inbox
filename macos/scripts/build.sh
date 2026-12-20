#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
configuration="${1:-release}"
case "$configuration" in debug|release) ;; *) echo 'Use debug or release.' >&2; exit 1 ;; esac
swift build --package-path "$root" -c "$configuration"
bin="$(swift build --package-path "$root" -c "$configuration" --show-bin-path)"
app="$root/dist/拾页.app"
if [[ "${SHIYE_LOCAL_TEST_BUNDLE:-0}" == 1 ]]; then app="$root/dist/拾页验收.app"; fi
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
install -m 755 "$bin/Shiye" "$app/Contents/MacOS/Shiye"
cp "$root/Resources/Info.plist" "$app/Contents/Info.plist"
if [[ "${SHIYE_LOCAL_TEST_BUNDLE:-0}" == 1 ]]; then
    /usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier com.shiye.macos.localtest' "$app/Contents/Info.plist"
fi
cp "$root/../openpencil-v1/Shiye-Mark.svg" "$app/Contents/Resources/Shiye-Mark.svg"
cp "$root/Resources/Menu-Mark.svg" "$app/Contents/Resources/Menu-Mark.svg"
icon_temp="$(mktemp -d)"
trap 'rm -rf "$icon_temp"' EXIT
mkdir "$icon_temp/AppIcon.iconset"
swift "$root/scripts/icon.swift" "$app/Contents/Resources/Shiye-Mark.svg" "$icon_temp/AppIcon.iconset"
iconutil -c icns "$icon_temp/AppIcon.iconset" -o "$app/Contents/Resources/AppIcon.icns"
codesign --force --sign - --entitlements "$root/Resources/Audio.entitlements" "$app"
codesign --verify --strict "$app"
printf '%s\n' "$app"
