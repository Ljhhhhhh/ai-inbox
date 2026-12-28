#!/bin/bash
set -euo pipefail
umask 077
root="$(cd "$(dirname "$0")/.." && pwd)"
backend="$root/../server"
app="$root/dist/浮标.app"
run="$(mktemp -d "${TMPDIR:-/tmp}/shiye-mac-verify.XXXXXX")"
printf '隔离运行目录 %s\n' "$run"
mkdir -p "$root/dist/boards" "$run/obsidian" "$run/native" "$run/keyboard"

[[ ! -e "$backend/.env" ]] || { echo 'server/.env 存在。请从不含本机配置的服务端副本运行隔离验收。'; exit 1; }
[[ -x "$backend/.venv/bin/shiye" ]] || { echo '隔离验收需要先准备服务端项目依赖。'; exit 1; }
export SHIYE_RUN_DIR="$run/service" SHIYE_PORT="${SHIYE_VERIFY_API_PORT:-18831}"
export SHIYE_PG_PORT="${SHIYE_VERIFY_PG_PORT:-18832}"
provider_port="${SHIYE_VERIFY_PROVIDER_PORT:-18833}"
for port in "$SHIYE_PORT" "$SHIYE_PG_PORT" "$provider_port"; do
    if lsof -nP -iTCP:"$port" -sTCP:LISTEN -t >/dev/null; then
        printf '隔离验收端口 %s 已占用。\n' "$port"
        exit 1
    fi
done
export SHIYE_OBSIDIAN_VAULT="$run/obsidian" SHIYE_AI_PROVIDER=openai_compatible SHIYE_AI_MODEL=shiye-mac-fixture
export SHIYE_AI_BASE_URL="http://127.0.0.1:$provider_port/v1" SHIYE_AI_API_KEY=synthetic-only
export SHIYE_AI_INFERENCE_LOCATION=合成本地替身 SHIYE_FETCH_ALLOW_PRIVATE_HOSTS="127.0.0.1:$provider_port"
export SHIYE_WORKER_POLL_SECONDS=0.12
export SHIYE_EMBED_PROVIDER=none SHIYE_FETCH_PROXY= SHIYE_BASIC_MEMORY_PROJECT=
export SHIYE_LIVE_AUDIO="$run/chinese.m4a"
export SHIYE_STT_PROVIDER=openai_compatible SHIYE_STT_MODEL=shiye-speech-fixture SHIYE_STT_LANGUAGE=zh
export SHIYE_STT_BASE_URL="http://127.0.0.1:$provider_port/v1" SHIYE_STT_API_KEY=synthetic-only
sh "$root/scripts/synthetic-audio.sh" "$SHIYE_LIVE_AUDIO"
export SHIYE_HOST=127.0.0.1 SHIYE_PUBLIC_BASE_URL="http://127.0.0.1:$SHIYE_PORT"
python3 "$root/Tests/SyntheticProvider.py" --port "$provider_port" > "$run/provider.log" 2>&1 &
provider_pid=$!
cleanup() {
    "$backend/scripts/dev.sh" down > /dev/null 2>&1 || true
    kill "$provider_pid" 2>/dev/null || true
    wait "$provider_pid" 2>/dev/null || true
    rm -f "$run/pair-code" "$run/feature-code" "$run/voice-code" "$run/blank-voice-code" "$run/edit-code" "$run/native-code" "$run/native/device-auth.json"
}
trap cleanup EXIT
"$backend/scripts/dev.sh" up
for scenario in pair feature voice blank-voice edit native; do "$backend/scripts/dev.sh" pair > "$run/$scenario-code"; done

export SHIYE_LIVE_URL="$SHIYE_PUBLIC_BASE_URL" SHIYE_LIVE_CODE_FILE="$run/pair-code"
export SHIYE_LIVE_FEATURE_CODE_FILE="$run/feature-code" SHIYE_LIVE_ARTICLE_URL="127.0.0.1:$provider_port"
export SHIYE_LIVE_OBSIDIAN="$SHIYE_OBSIDIAN_VAULT"
export SHIYE_LIVE_VOICE_CODE_FILE="$run/voice-code"
export SHIYE_LIVE_BLANK_VOICE_CODE_FILE="$run/blank-voice-code"
export SHIYE_LIVE_EDIT_CODE_FILE="$run/edit-code"
swift test --package-path "$root" 2>&1 | tee "$root/dist/test.log"
"$root/scripts/build.sh" release 2>&1 | tee "$root/dist/build.log"

run_bundle() {
    python3 -c 'import subprocess, sys; subprocess.run(sys.argv[1:], check=True, timeout=30)' "$app/Contents/MacOS/Shiye"
}
SHIYE_DATA_DIR="$run/native" SHIYE_FIXTURES=1 SHIYE_NATIVE_PAIR_SERVER="$SHIYE_LIVE_URL" \
    SHIYE_NATIVE_PAIR_CODE_FILE="$run/native-code" run_bundle > "$root/dist/native-pair.log" 2>&1
grep -E 'paired=true serverReceipt=true recordUploaded=true' "$root/dist/native-pair.log"
# 只有这一步要抢键盘焦点（验证浮窗真的能直接打字），约两秒。默认跳过，得到允许后再设 SHIYE_VERIFY_FOREGROUND=1。
if [[ "${SHIYE_VERIFY_FOREGROUND:-0}" == 1 ]]; then
    SHIYE_DATA_DIR="$run/keyboard" SHIYE_FIXTURES=1 SHIYE_KEYBOARD_SMOKE=1 SHIYE_BACKGROUND=0 \
        run_bundle > "$root/dist/native-keyboard.log" 2>&1
    grep -E 'panelKey=true saved=true closed=true' "$root/dist/native-keyboard.log"
else
    echo '跳过：全局浮窗的键盘焦点（需要占用前台）。'
fi
for board in 11 12 13 14 15; do
    mkdir "$run/board-$board"
    SHIYE_DATA_DIR="$run/board-$board" SHIYE_FIXTURES=1 SHIYE_BOARD="$board" \
        SHIYE_BOARD_EXIT=1 SHIYE_BOARD_OUTPUT="$run" run_bundle > "$run/board-$board.log" 2>&1
    test -s "$run/macos-$board.png"
    cp "$run/macos-$board.png" "$root/dist/boards/"
done
printf '画板 11–15 的原生渲染截图在 %s\n' "$root/dist/boards"
architecture="$(uname -m)"
archive="$root/dist/浮标-macOS-$architecture.zip"
ditto -c -k --sequesterRsrc --keepParent "$app" "$run/浮标.zip"
mv "$run/浮标.zip" "$archive"
printf '验收构建压缩包 %s\n' "$archive"
