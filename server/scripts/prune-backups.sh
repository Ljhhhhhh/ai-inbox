#!/usr/bin/env bash
# 清理超过保留天数的备份目录（只匹配 backup.sh 生成的 shiye-YYYYMMDDTHHMMSSZ 目录）。
# 用法：scripts/prune-backups.sh <备份根目录> [--days 30] [--dry-run]
set -euo pipefail
usage() { sed -n 2,3p "$0" >&2; exit 2; }
[[ $# -ge 1 ]] || usage
ROOT=$1
shift
DAYS=30
DRY_RUN=0
while [[ $# -gt 0 ]]; do
  case $1 in
    --days)
      [[ $# -ge 2 && $2 =~ ^[0-9]+$ ]] || usage
      DAYS=$2
      shift 2
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    *)
      usage
      ;;
  esac
done

[[ -d $ROOT ]] || { echo "备份根目录不存在：$ROOT" >&2; exit 1; }
ROOT=$(cd "$ROOT" && pwd)

# 兼容 BSD/macOS date 与 GNU/Linux date，计算 UTC 截止时间戳
if CUTOFF=$(date -u -v-"${DAYS}d" +%Y%m%dT%H%M%SZ 2>/dev/null); then
  :
elif CUTOFF=$(date -u -d "${DAYS} days ago" +%Y%m%dT%H%M%SZ 2>/dev/null); then
  :
else
  CUTOFF=$(python3 -c "import datetime, sys; d=int(sys.argv[1]); print((datetime.datetime.now(datetime.timezone.utc)-datetime.timedelta(days=d)).strftime('%Y%m%dT%H%M%SZ'))" "$DAYS")
fi

shopt -s nullglob
removed=0
kept=0
for entry in "$ROOT"/shiye-*; do
  # 只处理真实目录，绝不跟随符号链接，也绝不删除非标准命名目录
  [[ -d $entry && ! -L $entry ]] || continue
  base=$(basename "$entry")
  if [[ ! $base =~ ^shiye-([0-9]{8}T[0-9]{6}Z)$ ]]; then
    continue
  fi
  ts=${BASH_REMATCH[1]}
  if [[ $ts < $CUTOFF ]]; then
    if [[ $DRY_RUN == 1 ]]; then
      echo "将删除：$entry"
    else
      rm -rf -- "$entry"
      echo "已删除：$entry"
    fi
    removed=$((removed + 1))
  else
    kept=$((kept + 1))
  fi
done
echo "完成：到期=${removed} 保留=${kept}（截止 UTC ${CUTOFF}）"
