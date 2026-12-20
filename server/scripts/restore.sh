#!/usr/bin/env bash
# 用备份覆盖 compose 部署的数据库与附件。现有数据会被替换，请先备份。
# 用法：scripts/restore.sh <备份目录> --yes    中断后用同一份备份重新运行即可
set -euo pipefail
[[ $# == 2 && $2 == --yes ]] || { sed -n 2,3p "$0"; exit 2; }
IN=$(cd "$1" && pwd)
(cd "$IN" && shasum -a 256 -c SHA256SUMS >/dev/null) || { echo "备份校验失败，未做任何改动。" >&2; exit 1; }
SUM=$(shasum -a 256 <"$IN/SHA256SUMS" | cut -d' ' -f1)
NAME=$(basename "$IN" | tr -cd 'A-Za-z0-9._-')
cd "$(dirname "$0")/.."
DC=(docker compose --env-file "${SHIYE_ENV_FILE:-.env}")
q() { "${DC[@]}" exec -T db psql -v ON_ERROR_STOP=1 -U shiye -d "$1" -qtAc "$2" </dev/null; }
in_new() { "${DC[@]}" run --rm -T --no-deps api sh -c 'SHIYE_DATABASE_URL="${SHIYE_DATABASE_URL%/*}/shiye_restore" exec shiye "$@"' sh "$@" </dev/null; }
refuse() { STAGE=; echo "$1" >&2; exit 1; }
STAGE=before
trap 'rc=$?; if [[ $rc != 0 && $STAGE == before ]]; then
  echo "恢复未完成，现有数据库与附件没有改动。可以重新运行，或用 docker compose up -d 恢复服务。" >&2
elif [[ $rc != 0 && $STAGE == after ]]; then
  echo "数据库已切换，但恢复尚未完成。请用同一份备份重新运行，会接着完成。" >&2
fi' EXIT

"${DC[@]}" up -d --wait db
"${DC[@]}" exec -T db pg_restore --list <"$IN/db.dump" >/dev/null || refuse "备份无法读取，未做任何改动。"

# 切换后的库带有 restore:<备份校验值>:<备份名> 标记，全部完成才清除
STATE=$(q postgres "SELECT datallowconn::text || '|' || coalesce(shobj_description(oid, 'pg_database'), '') FROM pg_database WHERE datname = 'shiye'")
case $STATE in
  "") refuse "数据库 shiye 不存在，无法确认恢复前的状态，未做任何改动。若存在 shiye_before_restore，它就是恢复前的数据，请先改回 shiye 再运行。" ;;
  *"|restore:$SUM:"*) STAGE=after ;;
  *"|restore:"*) refuse "上次使用备份 ${STATE##*:} 的恢复尚未完成，未做任何改动。请先用那份备份重新运行。" ;;
  "false|"*) refuse "数据库 shiye 被禁止连接，原因不明，未做任何改动。" ;;
esac
"${DC[@]}" stop api worker

if [[ $STAGE == before ]]; then
  has() { [[ $(q "$1" "SELECT to_regclass('public.$2') IS NOT NULL") == t ]]; }
  # 完成的恢复一定会换新同步周期。两库相同说明旧版脚本在切换后中断，当前库缺少撤销记录
  if [[ $(q postgres "SELECT count(*) FROM pg_database WHERE datname = 'shiye_before_restore'") == 1 ]] && has shiye meta && has shiye_before_restore meta; then
    EPOCH="SELECT value FROM meta WHERE key = 'epoch'"
    [[ $(q shiye "$EPOCH") != "$(q shiye_before_restore "$EPOCH")" ]] || \
      refuse "上次恢复没有完成，当前数据库可能缺少设备撤销记录，未做任何改动。请先把 shiye_before_restore 改回 shiye 再运行。"
  fi

  # 在临时库里完成全部收尾，现有数据库一直不变
  q postgres 'DROP DATABASE IF EXISTS shiye_restore WITH (FORCE)'
  q postgres 'CREATE DATABASE shiye_restore'
  "${DC[@]}" exec -T db pg_restore -U shiye -d shiye_restore --no-owner --exit-on-error <"$IN/db.dump"
  in_new migrate
  VERSION_FLOOR=0 KEEP=()
  if has shiye changes && has shiye reminders; then
    VERSION_FLOOR=$(q shiye 'SELECT greatest((SELECT coalesce(max(version), 0) FROM changes), (SELECT coalesce(max(plan_version), 0) FROM reminders))')
  fi
  # 设备的令牌与撤销状态以现有数据库为准，备份里的旧令牌不会重新生效。现有数据库不认识的设备一律撤销。
  # 没有设备可参考时（例如在新机器上恢复），全部设备都要重新配对
  if has shiye devices && [[ $(q shiye 'SELECT count(*) > 0 FROM devices') == t ]]; then
    KEEP=(--keep-devices)
    q shiye 'COPY (SELECT id, token_hash, revoked_at FROM devices) TO STDOUT' |
      "${DC[@]}" exec -T db psql -v ON_ERROR_STOP=1 -U shiye -d shiye_restore -q --single-transaction \
        -c 'CREATE TEMP TABLE live (id uuid, token_hash text, revoked_at timestamptz)' -c 'COPY live FROM STDIN' \
        -c 'UPDATE devices d SET token_hash = live.token_hash, revoked_at = live.revoked_at FROM live WHERE live.id = d.id' \
        -c 'UPDATE devices SET revoked_at = coalesce(revoked_at, now()) WHERE id NOT IN (SELECT id FROM live)' \
        -c 'UPDATE devices SET is_primary_reminder = false WHERE revoked_at IS NOT NULL'
  fi
  in_new new-epoch --version-floor "$VERSION_FLOOR" ${KEEP[@]+"${KEEP[@]}"}
  "${DC[@]}" run --rm -T --no-deps api sh -c 'cd /data && rm -rf attachments.new attachments.part && mkdir attachments.part && tar -C attachments.part --strip-components=1 -xf - && mv attachments.part attachments.new' <"$IN/attachments.tar"

  # 一个事务内切换。新库先禁止连接，附件就位前服务无法启动
  q postgres 'DROP DATABASE IF EXISTS shiye_before_restore'
  q postgres "BEGIN; COMMENT ON DATABASE shiye_restore IS 'restore:$SUM:$NAME'; ALTER DATABASE shiye_restore ALLOW_CONNECTIONS false;
    ALTER DATABASE shiye RENAME TO shiye_before_restore; ALTER DATABASE shiye_restore RENAME TO shiye; COMMIT"
  STAGE=after
else
  echo "上次用这份备份的恢复已切换数据库，本次接着完成。"
fi

# 以下各步可重复执行
"${DC[@]}" run --rm -T --no-deps api sh -c 'cd /data && if [ -d attachments.new ]; then if [ -d attachments ]; then rm -rf attachments.old && mv attachments attachments.old; fi; mv attachments.new attachments; fi; [ -d attachments ]' </dev/null
q postgres 'ALTER DATABASE shiye ALLOW_CONNECTIONS true'
"${DC[@]}" up -d --wait api worker
q postgres 'COMMENT ON DATABASE shiye IS NULL'
STAGE=
echo "已恢复。"
echo "确认无误后，可删除恢复前的数据：数据库 shiye_before_restore 与 /data/attachments.old。"
