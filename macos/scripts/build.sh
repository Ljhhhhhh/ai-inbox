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
# 用固定证书签名：临时签名每次编译都算新程序，会读不到钥匙串里的配对令牌。
identity="${SHIYE_SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development|Developer ID Application/ {print $2; exit}')}"
[[ -n "$identity" ]] || echo '未找到签名证书，改用临时签名；重装后需要重新授权钥匙串。' >&2
codesign --force --sign "${identity:--}" --entitlements "$root/Resources/Audio.entitlements" "$app"
codesign --verify --strict "$app"
printf '%s\n' "$app"
