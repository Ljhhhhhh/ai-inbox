#!/usr/bin/env bash
# 备份 compose 部署：数据库与附件，可在服务运行时执行（自动兼容单人与多用户模式）。
# 用法：scripts/backup.sh <输出目录>    其他 compose 参数用 COMPOSE_PROJECT_NAME、SHIYE_ENV_FILE 指定
set -euo pipefail
umask 077
[[ $# == 1 ]] || { sed -n 2,3p "$0"; exit 2; }
mkdir -p "$1"; OUT=$(cd "$1" && pwd)/shiye-$(date -u +%Y%m%dT%H%M%SZ)
cd "$(dirname "$0")/.."
DC=(docker compose --env-file "${SHIYE_ENV_FILE:-.env}")
mkdir "$OUT.partial"
trap 'rm -rf "$OUT.partial"' EXIT

HAS_CONTROL=$("${DC[@]}" exec -T db psql -v ON_ERROR_STOP=1 -U shiye -d shiye -qtAc \
  "SELECT EXISTS (SELECT 1 FROM pg_namespace WHERE nspname = 'control')" </dev/null)

# 先数据库后附件：备份期间新增的附件只会多出来，不会让数据库引用缺失的文件
"${DC[@]}" exec -T db pg_dump -U shiye -Fc shiye >"$OUT.partial/db.dump"
if [[ $HAS_CONTROL == t ]]; then
  "${DC[@]}" exec -T api sh -c 'mkdir -p /data/users && tar -C /data -cf - users' >"$OUT.partial/attachments.tar"
  "${DC[@]}" exec -T db psql -v ON_ERROR_STOP=1 -U shiye -d shiye -qtAc "
    SELECT 'multi:' || (SELECT coalesce(max(version), 0) FROM control.schema_migrations) || ':' ||
      coalesce((
        SELECT max((xpath('/row/v/text()', query_to_xml(format('SELECT max(version) AS v FROM %I.schema_migrations', nspname), false, true, '')))[1]::text::int)
        FROM pg_namespace WHERE nspname ~ '^u_[0-9a-f]{32}\$'
      ), 0)
  " </dev/null >"$OUT.partial/schema_version"
else
  "${DC[@]}" exec -T api sh -c 'mkdir -p /data/attachments && tar -C /data -cf - attachments' >"$OUT.partial/attachments.tar"
  "${DC[@]}" exec -T db psql -U shiye -d shiye -tAc 'select max(version) from schema_migrations' >"$OUT.partial/schema_version"
fi
sha256() { if command -v shasum >/dev/null 2>&1; then shasum -a 256 "$@"; else sha256sum "$@"; fi; }
(cd "$OUT.partial" && sha256 db.dump attachments.tar schema_version >SHA256SUMS)
mv "$OUT.partial" "$OUT"; trap - EXIT
echo "$OUT"
