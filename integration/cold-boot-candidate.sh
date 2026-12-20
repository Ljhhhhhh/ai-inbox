#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
run=${1:?Pass the isolated directory from launch-candidate.sh}
[[ "$run" = /tmp/shiye-candidate.* && -f "$run/avd/candidate.ini" ]]
sdk="$root/android/.tooling/sdk"
adb=("$sdk/platform-tools/adb" -P 5053 -s emulator-5582)
export ANDROID_SDK_ROOT="$sdk" ANDROID_AVD_HOME="$run/avd" ANDROID_USER_HOME="$run/android-home" ANDROID_ADB_SERVER_PORT=5053
old=$("${adb[@]}" shell cat /proc/sys/kernel/random/boot_id | tr -d '\r')
[[ -n "$old" ]]
if [[ ${2:-sync} = sync ]]; then
    # Drain the guest filesystem before stopping QEMU for a hardware cold boot.
    "${adb[@]}" shell sync
fi
"${adb[@]}" emu kill
for _ in {1..100}; do
    if ! kill -0 "$(cat "$run/emulator.pid")" 2>/dev/null; then break; fi
    sleep 0.25
done
if kill -0 "$(cat "$run/emulator.pid")" 2>/dev/null; then exit 1; fi
"$sdk/emulator/emulator" -avd candidate -port 5582 -no-window -no-snapshot -no-boot-anim -no-audio -gpu swiftshader >> "$run/emulator.log" 2>&1 &
printf '%s\n' "$!" > "$run/emulator.pid"
for _ in {1..100}; do
    if [[ $("${adb[@]}" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r') = 1 ]]; then break; fi
    sleep 1
done
new=$("${adb[@]}" shell cat /proc/sys/kernel/random/boot_id | tr -d '\r')
[[ -n "$new" && "$old" != "$new" ]]
printf 'Before: %s\nAfter: %s\n' "$old" "$new" > "$root/integration/evidence/candidate/boot-ids.txt"
"${adb[@]}" shell am start -W -n app.shiye.mobile/.MainActivity
wait
