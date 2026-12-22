#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ANDROID_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
VERSION_FILE="$ANDROID_DIR/version.properties"

# 部署目标从环境变量或本机 ~/.config/shiye/publish.env 读取，不写入仓库
PUBLISH_ENV="$HOME/.config/shiye/publish.env"
if [[ -f "$PUBLISH_ENV" ]]; then
    source "$PUBLISH_ENV"
fi
SSH_HOST="${SHIYE_SSH_HOST:-}"
REMOTE_DIR="${SHIYE_REMOTE_DIR:-/srv/shiye-android-updates}"
BASE_URL="${SHIYE_UPDATE_BASE_URL:-}"
BASE_URL="${BASE_URL%/}"
RELEASE_NOTES="体验优化与问题修复"
KEEP_COUNT=3
BUMP=false
SKIP_TESTS=false
OVERRIDE_CODE=""
OVERRIDE_NAME=""

usage() {
    cat <<EOF
用法: $(basename "$0") [选项]

选项:
  --bump                 自动将 version.properties 中的 VERSION_CODE + 1
  --version-code <N>     指定并写入 VERSION_CODE
  --version-name <X.Y.Z> 指定并写入 VERSION_NAME
  --notes <文本>         本次更新说明（显示在客户端更新弹窗与下载页）
  --host <ssh-host>      目标 SSH 主机别名（默认: $SHIYE_SSH_HOST）
  --base-url <url>       公开访问基础 URL（默认: $SHIYE_UPDATE_BASE_URL）
  --remote-dir <dir>     远程静态目录（默认: /srv/shiye-android-updates）
  --keep <N>             服务器保留最近 N 个 APK（默认: 3）
  --skip-tests           跳过 Gradle 单元测试
  -h, --help             显示帮助
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --bump) BUMP=true; shift ;;
        --version-code) OVERRIDE_CODE="$2"; shift 2 ;;
        --version-name) OVERRIDE_NAME="$2"; shift 2 ;;
        --notes) RELEASE_NOTES="$2"; shift 2 ;;
        --host) SSH_HOST="$2"; shift 2 ;;
        --base-url) BASE_URL="${2%/}"; shift 2 ;;
        --remote-dir) REMOTE_DIR="$2"; shift 2 ;;
        --keep) KEEP_COUNT="$2"; shift 2 ;;
        --skip-tests) SKIP_TESTS=true; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "未知参数: $1" >&2; usage; exit 1 ;;
    esac
done

if [[ -z "$SSH_HOST" || -z "$BASE_URL" ]]; then
    echo "错误: 缺少部署目标。请在 $PUBLISH_ENV 中设置 SHIYE_SSH_HOST 与 SHIYE_UPDATE_BASE_URL，或传入 --host 与 --base-url。" >&2
    exit 1
fi

if [[ ! -f "$VERSION_FILE" ]]; then
    echo "缺少 $VERSION_FILE" >&2
    exit 1
fi

CURRENT_CODE="$(grep -E '^VERSION_CODE=' "$VERSION_FILE" | head -n1 | cut -d= -f2- | tr -d '[:space:]')"
CURRENT_NAME="$(grep -E '^VERSION_NAME=' "$VERSION_FILE" | head -n1 | cut -d= -f2- | tr -d '[:space:]')"
EXPECTED_CERT_SHA256="$(grep -E '^EXPECTED_CERT_SHA256=' "$VERSION_FILE" | head -n1 | cut -d= -f2- | tr -d '[:space:]' | tr '[:upper:]' '[:lower:]')"

VERSION_CODE="${OVERRIDE_CODE:-$CURRENT_CODE}"
if [[ "$BUMP" == true && -z "$OVERRIDE_CODE" ]]; then
    VERSION_CODE="$((CURRENT_CODE + 1))"
fi
VERSION_NAME="${OVERRIDE_NAME:-$CURRENT_NAME}"

if [[ "$VERSION_CODE" != "$CURRENT_CODE" || "$VERSION_NAME" != "$CURRENT_NAME" ]]; then
    {
        printf "VERSION_CODE=%s\n" "$VERSION_CODE"
        printf "VERSION_NAME=%s\n" "$VERSION_NAME"
        if [[ -n "$EXPECTED_CERT_SHA256" ]]; then
            printf "EXPECTED_CERT_SHA256=%s\n" "$EXPECTED_CERT_SHA256"
        fi
    } > "$VERSION_FILE"
    echo "==> 已更新 version.properties: v${VERSION_NAME} (${VERSION_CODE})"
fi

SIGNING_FOUND=false
if [[ -n "${SHIYE_KEYSTORE_FILE:-}" && -f "${SHIYE_KEYSTORE_FILE:-}" ]]; then
    SIGNING_FOUND=true
elif [[ -f "$ANDROID_DIR/signing.properties" || -f "$HOME/.config/shiye/android-signing.properties" ]]; then
    SIGNING_FOUND=true
fi
if [[ "$SIGNING_FOUND" != true ]]; then
    echo "错误: 未找到 Android 发布签名配置（~/.config/shiye/android-signing.properties 或 android/signing.properties 或 SHIYE_KEYSTORE_* 环境变量）。" >&2
    exit 1
fi

echo "==> 构建拾页 Android Release v${VERSION_NAME} (${VERSION_CODE})"
pushd "$ANDROID_DIR" >/dev/null
if [[ "$SKIP_TESTS" == true ]]; then
    ./gradlew :app:assembleRelease -PupdateManifestUrl="$BASE_URL/latest.json"
else
    ./gradlew :app:testDebugUnitTest :app:assembleRelease -PupdateManifestUrl="$BASE_URL/latest.json"
fi
popd >/dev/null

APK_SRC="$ANDROID_DIR/app/build/outputs/apk/release/app-release.apk"
if [[ ! -f "$APK_SRC" ]]; then
    echo "错误: 未生成签名包 $APK_SRC（请检查 signingConfig 是否生效）" >&2
    exit 1
fi

APKSIGNER="$(ls -1 "$ANDROID_DIR/.tooling/sdk/build-tools"/*/apksigner 2>/dev/null | sort -V | tail -n1 || true)"
if [[ -z "$APKSIGNER" ]]; then
    echo "错误: 未找到 apksigner，无法校验发布包签名一致性，已中止发布。" >&2
    exit 1
fi
echo "==> 校验 APK 签名与证书指纹锁定"
VERIFY_OUT="$("$APKSIGNER" verify --verbose --print-certs "$APK_SRC")"
echo "$VERIFY_OUT" | grep -E "Verified using v[123]|Signer #1 certificate (DN|SHA-256)" || true
ACTUAL_CERT_SHA256="$(echo "$VERIFY_OUT" | awk -F': ' '/Signer #1 certificate SHA-256 digest/{print tolower($2); exit}' | tr -d '[:space:]')"
if [[ -z "$ACTUAL_CERT_SHA256" ]]; then
    echo "错误: 无法读取 APK 证书 SHA-256 指纹，已中止发布。" >&2
    exit 1
fi
if [[ -n "$EXPECTED_CERT_SHA256" && "$ACTUAL_CERT_SHA256" != "$EXPECTED_CERT_SHA256" ]]; then
    echo "错误: APK 签名证书指纹不匹配！预期=$EXPECTED_CERT_SHA256 实际=$ACTUAL_CERT_SHA256" >&2
    echo "继续发布会导致已安装设备出现「签名冲突」无法覆盖更新，已中止。详见 docs/android-release-signing.md。" >&2
    exit 1
fi

APK_NAME="shiye-${VERSION_NAME}-${VERSION_CODE}.apk"
APK_SHA256="$(shasum -a 256 "$APK_SRC" | awk '{print $1}')"
APK_SIZE="$(stat -f%z "$APK_SRC" 2>/dev/null || stat -c%s "$APK_SRC")"
PUBLISHED_AT="$(date -u +"%Y-%m-%dT%H:%M:%SZ")"
APK_URL="${BASE_URL}/${APK_NAME}"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

python3 - "$TMP_DIR/latest.json" "$TMP_DIR/index.html" \
    "$VERSION_CODE" "$VERSION_NAME" "$APK_URL" "$APK_NAME" "$APK_SHA256" "$APK_SIZE" "$RELEASE_NOTES" "$PUBLISHED_AT" <<'PY'
import html
import json
import sys
from datetime import datetime, timedelta, timezone

json_path, html_path, v_code, v_name, apk_url, apk_name, sha256, byte_size, notes, published_at = sys.argv[1:]
v_code_int = int(v_code)
byte_size_int = int(byte_size)
size_mb = f"{byte_size_int / (1024 * 1024):.1f} MB"

manifest = {
    "version_code": v_code_int,
    "version_name": v_name,
    "apk_url": apk_url,
    "sha256": sha256,
    "byte_size": byte_size_int,
    "release_notes": notes,
    "published_at": published_at,
    "min_supported_version_code": 1,
}
with open(json_path, "w", encoding="utf-8") as f:
    json.dump(manifest, f, ensure_ascii=False, indent=2)
    f.write("\n")

try:
    dt = datetime.fromisoformat(published_at.replace("Z", "+00:00")).astimezone(timezone(timedelta(hours=8)))
    published_display = dt.strftime("%Y-%m-%d %H:%M")
except ValueError:
    published_display = published_at

note_lines = [ln.strip() for ln in notes.splitlines() if ln.strip()]
if note_lines:
    notes_html = "".join(f"<p>{html.escape(line)}</p>" for line in note_lines)
else:
    notes_html = "<p>常规优化与修复</p>"

page = f"""<!doctype html>
<html lang="zh-CN">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>拾页 Android v{html.escape(v_name)}</title>
  <style>
    :root {{
      color-scheme: light dark;
      --bg: #fcfbf6;
      --card: #f2f6f2;
      --card-border: #d5dfd7;
      --ink: #1c302a;
      --heading: #143e35;
      --muted: #52665e;
      --btn-bg: #143e35;
      --btn-fg: #fcfbf6;
      --code-bg: #e5ede7;
      --accent: #da532b;
    }}
    @media (prefers-color-scheme: dark) {{
      :root {{
        --bg: #111816;
        --card: #1b2824;
        --card-border: #2c3f39;
        --ink: #e6ece8;
        --heading: #e6ece8;
        --muted: #9eb2aa;
        --btn-bg: #8cc5b3;
        --btn-fg: #0e241e;
        --code-bg: #14201c;
        --accent: #eb6f49;
      }}
    }}
    * {{ box-sizing: border-box; }}
    body {{
      margin: 0;
      min-height: 100dvh;
      padding: 28px 16px;
      font-family: -apple-system, BlinkMacSystemFont, "PingFang SC", "Noto Sans CJK SC", sans-serif;
      background: var(--bg);
      color: var(--ink);
      display: flex;
      align-items: center;
      justify-content: center;
      -webkit-font-smoothing: antialiased;
    }}
    .card {{
      width: 100%;
      max-width: 440px;
      background: var(--card);
      border: 1px solid var(--card-border);
      border-radius: 20px;
      padding: 26px 22px;
    }}
    .brand {{
      display: flex;
      align-items: center;
      gap: 12px;
      margin-bottom: 10px;
    }}
    .mark {{
      width: 34px;
      height: 34px;
      flex: none;
    }}
    h1 {{
      margin: 0;
      font-size: 22px;
      line-height: 1.3;
      font-weight: 600;
      color: var(--heading);
    }}
    .meta {{
      color: var(--muted);
      font-size: 13px;
      line-height: 1.6;
    }}
    .notes {{
      margin: 18px 0 22px;
      padding-top: 14px;
      border-top: 1px solid var(--card-border);
      font-size: 15px;
      line-height: 1.7;
      color: var(--ink);
    }}
    .notes p {{
      margin: 0 0 8px;
    }}
    .notes p:last-child {{
      margin-bottom: 0;
    }}
    .btn {{
      display: block;
      width: 100%;
      text-align: center;
      text-decoration: none;
      background: var(--btn-bg);
      color: var(--btn-fg);
      font-weight: 600;
      padding: 14px 18px;
      border-radius: 12px;
      font-size: 16px;
    }}
    .btn:active {{ opacity: 0.88; }}
    .footer {{
      margin-top: 18px;
      padding-top: 14px;
      border-top: 1px solid var(--card-border);
      color: var(--muted);
      font-size: 12px;
      line-height: 1.7;
    }}
    .hash {{
      display: block;
      margin-top: 4px;
      padding: 8px 10px;
      border-radius: 8px;
      background: var(--code-bg);
      color: var(--ink);
      font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
      font-size: 11px;
      line-height: 1.5;
      word-break: break-all;
    }}
    .footer a {{
      color: var(--ink);
      text-underline-offset: 2px;
    }}
  </style>
</head>
<body>
  <main class="card">
    <div class="brand">
      <svg class="mark" viewBox="0 0 240 240" fill="none" aria-hidden="true">
        <path d="M118 28C158 28 202 72 202 112C180 113 148 114 132 98C116 82 117 50 118 28Z" fill="var(--accent)"/>
        <path d="M38 158V68C38 44 54 28 78 28H118C158 28 202 72 202 112V172C202 196 186 212 162 212H92" stroke="var(--btn-bg)" stroke-width="22" stroke-linecap="round" stroke-linejoin="round"/>
      </svg>
      <div>
        <h1>拾页 Android v{html.escape(v_name)}</h1>
        <div class="meta">Build {v_code_int} · {size_mb} · {html.escape(published_display)}</div>
      </div>
    </div>
    <div class="notes">{notes_html}</div>
    <a class="btn" href="{html.escape(apk_name)}">下载最新安装包（APK）</a>
    <div class="footer">
      <div>如之前装过早期调试包提示「签名冲突」，先卸载旧版再安装即可（数据在服务器，配对后自动恢复）；此后均支持应用内直接覆盖升级。</div>
      <div style="margin-top:10px;">SHA-256 校验值</div>
      <code class="hash">{html.escape(sha256)}</code>
      <div style="margin-top:10px;">更新清单：<a href="latest.json">latest.json</a></div>
    </div>
  </main>
</body>
</html>
"""
with open(html_path, "w", encoding="utf-8") as f:
    f.write(page)
PY

echo "==> 上传安装包到 ${SSH_HOST}:${REMOTE_DIR}"
scp -q "$APK_SRC" "${SSH_HOST}:${REMOTE_DIR}/.tmp.${APK_NAME}"
scp -q "$TMP_DIR/latest.json" "${SSH_HOST}:${REMOTE_DIR}/.tmp.latest.json"
scp -q "$TMP_DIR/index.html" "${SSH_HOST}:${REMOTE_DIR}/.tmp.index.html"

ssh -o BatchMode=yes "$SSH_HOST" "
set -euo pipefail
cd '$REMOTE_DIR'
chmod 644 '.tmp.${APK_NAME}' '.tmp.latest.json' '.tmp.index.html'
mv -f '.tmp.${APK_NAME}' '${APK_NAME}'
ln -sfn '${APK_NAME}' latest.apk
mv -f '.tmp.latest.json' latest.json
mv -f '.tmp.index.html' index.html
ls -1t shiye-*.apk 2>/dev/null | tail -n +$((KEEP_COUNT + 1)) | xargs -r rm -f
ls -lh '$REMOTE_DIR'
"

echo "==> 验收公网 HTTPS 更新接口"
MANIFEST_URL="${BASE_URL}/latest.json"
FETCHED_JSON="$(curl -fsSL "$MANIFEST_URL")"
python3 - "$FETCHED_JSON" "$VERSION_CODE" "$VERSION_NAME" "$APK_SHA256" "$APK_SIZE" <<'PY'
import json
import sys

data = json.loads(sys.argv[1])
assert data["version_code"] == int(sys.argv[2]), f"version_code mismatch: {data}"
assert data["version_name"] == sys.argv[3], f"version_name mismatch: {data}"
assert data["sha256"] == sys.argv[4], f"sha256 mismatch: {data}"
assert data["byte_size"] == int(sys.argv[5]), f"byte_size mismatch: {data}"
print("MANIFEST_VERIFY_OK:", data["version_name"], f"({data['version_code']})", data["byte_size"], "bytes")
PY

APK_HEADERS="$(curl -fsSI "$APK_URL")"
echo "$APK_HEADERS" | grep -iE "^HTTP/|^Content-Type:|^Content-Length:|^Cache-Control:" || true
REMOTE_LEN="$(echo "$APK_HEADERS" | awk -F': ' 'tolower($1)=="content-length"{gsub(/\r/,"",$2); print $2}' | tail -n1)"
if [[ "$REMOTE_LEN" != "$APK_SIZE" ]]; then
    echo "错误: 公网 APK Content-Length ($REMOTE_LEN) 与本地大小 ($APK_SIZE) 不一致" >&2
    exit 1
fi

echo "==> 发布成功!"
echo "    下载页: ${BASE_URL}/"
echo "    清单地址: ${MANIFEST_URL}"
echo "    安装包: ${APK_URL}"
echo "    SHA-256: ${APK_SHA256}"
