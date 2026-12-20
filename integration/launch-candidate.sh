#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
run=${1:?Pass an empty temporary directory for the test run}
[[ "$run" = /tmp/shiye-candidate.* && -d "$run" && -z "$(ls -A "$run")" ]]
umask 077
sdk="$root/android/.tooling/sdk"
mkdir -p "$run/avd/candidate.avd" "$run/android-home" "$run/mac-library" "$run/mac-package"
cp android/.tooling/avd/shiye.avd/config.ini "$run/avd/candidate.avd/config.ini"
printf 'avd.ini.encoding=UTF-8\npath=%s/avd/candidate.avd\ntarget=android-35\n' "$run" > "$run/avd/candidate.ini"
ditto -x -k 'macos/dist/拾页-macOS-arm64.zip' "$run/mac-package"
shasum -a 256 'macos/dist/拾页-macOS-arm64.zip' android/dist/shiye-v1-voice149-debug.apk > "$run/candidate-versions.txt"
export PYTHONDONTWRITEBYTECODE=1
python3 integration/isolated_service.py --api 18941 --pg 18942 > "$run/service.log" 2>&1 &
printf '%s\n' "$!" > "$run/service.pid"
python3 integration/netproxy.py --upstream 18941 --mac 18943 --android 18944 --run "$run" > "$run/proxy.log" 2>&1 &
printf '%s\n' "$!" > "$run/proxy.pid"
export ANDROID_SDK_ROOT="$sdk" ANDROID_AVD_HOME="$run/avd" ANDROID_USER_HOME="$run/android-home" ANDROID_ADB_SERVER_PORT=5053
"$sdk/platform-tools/adb" -P 5053 start-server
"$sdk/emulator/emulator" -avd candidate -port 5582 -no-window -no-snapshot -no-boot-anim -no-audio -gpu swiftshader > "$run/emulator.log" 2>&1 &
printf '%s\n' "$!" > "$run/emulator.pid"
SHIYE_DATA_DIR="$run/mac-library" "$run/mac-package/拾页.app/Contents/MacOS/Shiye" > "$run/mac.log" 2>&1 &
printf '%s\n' "$!" > "$run/mac.pid"
swiftc -module-cache-path "$run/swift-cache" integration/mac-ui.swift -o "$run/mac-ui"
wait
