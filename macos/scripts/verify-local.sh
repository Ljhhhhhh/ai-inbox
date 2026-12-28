#!/bin/bash
set -euo pipefail
umask 077
root="$(cd "$(dirname "$0")/.." && pwd)"
run="$(mktemp -d "${TMPDIR:-/tmp}/shiye-mac-local.XXXXXX")"
printf '隔离原生运行目录 %s\n' "$run"
mkdir -p "$run/shortcut" "$run/audio/Audio" "$root/dist"
app="$root/dist/浮标验收.app"
SHIYE_LOCAL_TEST_BUNDLE=1 "$root/scripts/build.sh" release > "$root/dist/acceptance-build.log" 2>&1
codesign --verify --strict "$app"
/usr/bin/swiftc -parse-as-library "$root/Tests/Native/ShortcutHost.swift" -o "$run/ShortcutHost"
sh "$root/scripts/synthetic-audio.sh" "$run/chinese.m4a"
cp "$run/chinese.m4a" "$run/audio/Audio/3016E642-41BE-4ADE-8F11-10855163F257.m4a"
cp "$run/chinese.m4a" "$root/dist/synthetic-chinese-audio.m4a"
run_bounded() {
    python3 -c 'import subprocess, sys; sys.exit(subprocess.run(sys.argv[1:], timeout=40).returncode)' "$@"
}
{
    SHIYE_LOCAL_ACCEPTANCE=permissions SHIYE_DATA_DIR="$run/audio" run_bounded "$app/Contents/MacOS/Shiye"
    SHIYE_LOCAL_ACCEPTANCE=reopen-audio SHIYE_DATA_DIR="$run/audio" run_bounded "$app/Contents/MacOS/Shiye"
} 2>&1 | tee "$root/dist/native-permissions.log"
grep -q 'Synthetic audio attachment: saved=true' "$root/dist/native-permissions.log"
grep -q 'Saved audio after relaunch: attached=true decoded=true started=true advancing=true' "$root/dist/native-permissions.log"
# 跨应用快捷键只能在前台验证，会占用屏幕和键盘。
SHIYE_BACKGROUND=0 run_bounded "$run/ShortcutHost" "$run/shortcut" "$app" 2>&1 | tee "$root/dist/native-cross-app.log"
grep -q 'conflictRejected=true priorKeyPreserved=true changed=true' "$root/dist/native-cross-app.log"
grep -q 'saved=true cancelled=true focusedEditorRestored=true' "$root/dist/native-cross-app.log"
