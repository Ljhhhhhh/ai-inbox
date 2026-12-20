#!/usr/bin/env bash
# 备份 compose 部署：数据库与附件，可在服务运行时执行。
# 用法：scripts/backup.sh <输出目录>    其他 compose 参数用 COMPOSE_PROJECT_NAME、SHIYE_ENV_FILE 指定
set -euo pipefail
umask 077
[[ $# == 1 ]] || { sed -n 2,3p "$0"; exit 2; }
mkdir -p "$1"; OUT=$(cd "$1" && pwd)/shiye-$(date -u +%Y%m%dT%H%M%SZ)
cd "$(dirname "$0")/.."
DC=(docker compose --env-file "${SHIYE_ENV_FILE:-.env}")
mkdir "$OUT.partial"
trap 'rm -rf "$OUT.partial"' EXIT
# 先数据库后附件：备份期间新增的附件只会多出来，不会让数据库引用缺失的文件
"${DC[@]}" exec -T db pg_dump -U shiye -Fc shiye >"$OUT.partial/db.dump"
"${DC[@]}" exec -T api sh -c 'mkdir -p /data/attachments && tar -C /data -cf - attachments' >"$OUT.partial/attachments.tar"
"${DC[@]}" exec -T db psql -U shiye -d shiye -tAc 'select max(version) from schema_migrations' >"$OUT.partial/schema_version"
(cd "$OUT.partial" && shasum -a 256 db.dump attachments.tar schema_version >SHA256SUMS)
mv "$OUT.partial" "$OUT"; trap - EXIT
echo "$OUT"
