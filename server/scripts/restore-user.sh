#!/usr/bin/env bash
# 从多用户备份中只恢复指定的一个用户，绝不触碰任何其他用户的数据与附件。
# 用法：scripts/restore-user.sh <备份目录> <user_id> --yes [--recreate]
set -euo pipefail
usage() { sed -n 2,3p "$0" >&2; exit 2; }
[[ $# -ge 3 && $# -le 4 ]] || usage
BACKUP_ARG=$1
USER_ARG=$2
shift 2
YES=0
RECREATE=0
for arg in "$@"; do
  case $arg in
    --yes) YES=1 ;;
    --recreate) RECREATE=1 ;;
    *) usage ;;
  esac
done
[[ $YES == 1 ]] || usage

# 支持 32 位 hex 或带连字符的标准 UUID
RAW_HEX=$(tr '[:upper:]' '[:lower:]' <<<"${USER_ARG//-/}")
if [[ ! $RAW_HEX =~ ^[0-9a-f]{32}$ ]]; then
  echo "用户编号格式不对：$USER_ARG" >&2
  exit 2
fi
if [[ $USER_ARG == *-* && ! $(tr '[:upper:]' '[:lower:]' <<<"$USER_ARG") =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]]; then
  echo "用户编号格式不对：$USER_ARG" >&2
  exit 2
fi
UHEX=$RAW_HEX
UUID_CANON="${UHEX:0:8}-${UHEX:8:4}-${UHEX:12:4}-${UHEX:16:4}-${UHEX:20:12}"
USCHEMA="u_${UHEX}"

sha256() { if command -v shasum >/dev/null 2>&1; then shasum -a 256 "$@"; else sha256sum "$@"; fi; }
IN=$(cd "$BACKUP_ARG" && pwd)
(cd "$IN" && sha256 -c SHA256SUMS >/dev/null) || { echo "备份校验失败，未做任何改动。" >&2; exit 1; }
cd "$(dirname "$0")/.."
DC=(docker compose --env-file "${SHIYE_ENV_FILE:-.env}")
q() { "${DC[@]}" exec -T db psql -v ON_ERROR_STOP=1 -U shiye -d "$1" -qtAc "$2" </dev/null; }
in_tmp() { "${DC[@]}" run --rm -T --no-deps api sh -c 'SHIYE_DATABASE_URL="${SHIYE_DATABASE_URL%/*}/shiye_user_restore" exec shiye "$@"' sh "$@" </dev/null; }
refuse() { STAGE=; echo "$1" >&2; exit 1; }

TMP_SQL=""
STAGE=before
cleanup() {
  rc=$?
  [[ -n $TMP_SQL ]] && rm -f "$TMP_SQL"
  if [[ $STAGE == active ]]; then
    q postgres 'DROP DATABASE IF EXISTS shiye_user_restore WITH (FORCE)' >/dev/null 2>&1 || true
  fi
  if [[ $rc != 0 && $STAGE == before ]]; then
    echo "单用户恢复未开始，现有数据库与附件没有改动。" >&2
  elif [[ $rc != 0 && $STAGE == active ]]; then
    echo "单用户恢复中途失败，请检查状态后再重新运行或启动服务。" >&2
  fi
}
trap cleanup EXIT

"${DC[@]}" up -d --wait db
LIST=$("${DC[@]}" exec -T db pg_restore --list <"$IN/db.dump") || refuse "备份无法读取，未做任何改动。"
grep -q ' SCHEMA - control ' <<<"$LIST" || refuse "这不是多用户模式的备份，未做任何改动。"
grep -q " SCHEMA - ${USCHEMA} " <<<"$LIST" || refuse "备份中不包含用户 ${UUID_CANON}，未做任何改动。"
[[ $(q shiye "SELECT to_regclass('control.users') IS NOT NULL") == t ]] || refuse "当前数据库不是多用户模式，未做任何改动。"

LIVE_EXISTS=$(q shiye "SELECT count(*) FROM control.users WHERE id = '${UUID_CANON}'::uuid")
if [[ $LIVE_EXISTS == 0 && $RECREATE == 0 ]]; then
  refuse "用户 ${UUID_CANON} 不存在于当前数据库（可能已注销），默认拒绝复活。如确需按备份重建账号，请显式传入 --recreate。"
fi

"${DC[@]}" stop api worker
STAGE=active

# 在临时库里恢复备份并执行迁移，绝不触碰其他用户
q postgres 'DROP DATABASE IF EXISTS shiye_user_restore WITH (FORCE)'
q postgres 'CREATE DATABASE shiye_user_restore'
"${DC[@]}" exec -T db pg_restore -U shiye -d shiye_user_restore --no-owner --exit-on-error <"$IN/db.dump"
[[ $(q shiye_user_restore "SELECT count(*) FROM control.users WHERE id = '${UUID_CANON}'::uuid") == 1 ]] || \
  refuse "备份的 control.users 中缺少用户 ${UUID_CANON}，未改动现库。"
in_tmp migrate

VERSION_FLOOR=0
KEEP=()
if [[ $LIVE_EXISTS == 1 ]]; then
  if [[ $(q shiye "SELECT to_regclass('${USCHEMA}.changes') IS NOT NULL AND to_regclass('${USCHEMA}.reminders') IS NOT NULL") == t ]]; then
    VERSION_FLOOR=$(q shiye "SELECT greatest((SELECT coalesce(max(version), 0) FROM ${USCHEMA}.changes), (SELECT coalesce(max(plan_version), 0) FROM ${USCHEMA}.reminders))")
  fi
  if [[ $(q shiye "SELECT to_regclass('${USCHEMA}.devices') IS NOT NULL") == t ]] && [[ $(q shiye "SELECT count(*) > 0 FROM ${USCHEMA}.devices") == t ]]; then
    KEEP=(--keep-devices)
    q shiye "COPY (SELECT id, token_hash, revoked_at FROM ${USCHEMA}.devices) TO STDOUT" |
      "${DC[@]}" exec -T db psql -v ON_ERROR_STOP=1 -U shiye -d shiye_user_restore -q --single-transaction \
        -c 'CREATE TEMP TABLE live (id uuid, token_hash text, revoked_at timestamptz)' -c 'COPY live FROM STDIN' \
        -c "UPDATE ${USCHEMA}.devices d SET token_hash = live.token_hash, revoked_at = live.revoked_at FROM live WHERE live.id = d.id" \
        -c "UPDATE ${USCHEMA}.devices SET revoked_at = coalesce(revoked_at, now()) WHERE id NOT IN (SELECT id FROM live)" \
        -c "UPDATE ${USCHEMA}.devices SET is_primary_reminder = false WHERE revoked_at IS NOT NULL"
  fi
else
  # --recreate：校验邮箱不与现有其他用户冲突、等级仍存在；且不传 --keep-devices，全部旧设备强制撤销
  BACKUP_EMAIL=$(q shiye_user_restore "SELECT coalesce(email, '') FROM control.users WHERE id = '${UUID_CANON}'::uuid")
  if [[ -n $BACKUP_EMAIL ]]; then
    EMAIL_SQL=$(q shiye_user_restore "SELECT quote_literal(email) FROM control.users WHERE id = '${UUID_CANON}'::uuid")
    if [[ $(q shiye "SELECT count(*) FROM control.users WHERE email = ${EMAIL_SQL} AND id <> '${UUID_CANON}'::uuid") != 0 ]]; then
      refuse "备份用户的邮箱已被当前数据库中的其他账号占用，无法重建，未改动现库。"
    fi
  fi
  PLAN_SQL=$(q shiye_user_restore "SELECT quote_literal(plan) FROM control.users WHERE id = '${UUID_CANON}'::uuid")
  if [[ $(q shiye "SELECT count(*) FROM control.plans WHERE name = ${PLAN_SQL}") != 1 ]]; then
    refuse "备份用户的等级在当前数据库中不存在，无法重建，未改动现库。"
  fi
fi

# 只对目标用户换同步周期、抬高版本号并处理设备撤销
in_tmp new-epoch --user "$UUID_CANON" --version-floor "$VERSION_FLOOR" ${KEEP[@]+"${KEEP[@]}"}

# 导出单用户 schema 并在现库单事务内原子替换，绝不触碰其他用户 schema
TMP_SQL=$(mktemp)
{
  if [[ $LIVE_EXISTS == 0 ]]; then
    q shiye_user_restore "SELECT format('INSERT INTO control.users (id, status, created_at, email, plan) VALUES (%L::uuid, %L, %L::timestamptz, %L, %L);', id, 'active', created_at, email, plan) FROM control.users WHERE id = '${UUID_CANON}'::uuid"
  fi
  echo "DELETE FROM control.pairing_codes WHERE user_id = '${UUID_CANON}'::uuid;"
  echo "DROP SCHEMA IF EXISTS ${USCHEMA} CASCADE;"
  "${DC[@]}" exec -T db pg_dump -U shiye --no-owner --no-privileges -n "$USCHEMA" shiye_user_restore
} >"$TMP_SQL"

"${DC[@]}" exec -T db psql -v ON_ERROR_STOP=1 --single-transaction -U shiye -d shiye -q <"$TMP_SQL"
rm -f "$TMP_SQL"; TMP_SQL=""

# 只提取并原子替换 /data/users/<hex>，备份旧目录到 /data/users/<hex>.old，绝不触碰其他用户目录
"${DC[@]}" run --rm -T --no-deps api python3 -c '
import os, shutil, sys, tarfile
from pathlib import Path, PurePosixPath

users_dir = Path(sys.argv[1]) / "users"
uhex = sys.argv[2]
users_dir.mkdir(parents=True, exist_ok=True)
prefix = f"users/{uhex}"
part = users_dir / f"{uhex}.part"
new_dir = users_dir / f"{uhex}.new"
old_dir = users_dir / f"{uhex}.old"
cur_dir = users_dir / uhex

shutil.rmtree(part, ignore_errors=True)
shutil.rmtree(new_dir, ignore_errors=True)
part.mkdir(parents=True, exist_ok=True)

with tarfile.open(fileobj=sys.stdin.buffer, mode="r|*") as tf:
    for member in tf:
        name = member.name.lstrip("./")
        if name == prefix or name.startswith(prefix + "/"):
            rel = name[len(prefix):].lstrip("/")
            if not rel:
                continue
            p = PurePosixPath(rel)
            if p.is_absolute() or ".." in p.parts:
                raise SystemExit(f"非法归档路径：{member.name}")
            if member.issym() or member.islnk():
                raise SystemExit(f"不允许符号链接：{member.name}")
            target = part / rel
            if member.isdir():
                target.mkdir(parents=True, exist_ok=True)
            elif member.isfile():
                target.parent.mkdir(parents=True, exist_ok=True)
                src = tf.extractfile(member)
                if src is not None:
                    with target.open("wb") as dst:
                        shutil.copyfileobj(src, dst)

part.rename(new_dir)
if cur_dir.exists():
    shutil.rmtree(old_dir, ignore_errors=True)
    cur_dir.rename(old_dir)
new_dir.rename(cur_dir)
' /data "$UHEX" <"$IN/attachments.tar"

q postgres 'DROP DATABASE IF EXISTS shiye_user_restore WITH (FORCE)'
"${DC[@]}" up -d --wait api worker
STAGE=
echo "已恢复用户 ${UUID_CANON}。"
echo "确认无误后，可删除该用户恢复前的附件目录：/data/users/${UHEX}.old。"
