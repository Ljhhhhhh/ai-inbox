#!/usr/bin/env bash
# 本机隔离环境：独立 PostgreSQL 集群（18742）+ API（18741）+ 后台进程，数据全在 server/.run 内。
# 用法：scripts/dev.sh up | down | restart | pair | status | reset | psql | logs | run <shiye 子命令>
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD
RUN=${SHIYE_RUN_DIR:-$ROOT/.run}
PGPORT_LOCAL=${SHIYE_PG_PORT:-18742}
export SHIYE_PORT=${SHIYE_PORT:-18741}
mkdir -p "$RUN"; chmod 700 "$RUN"
if [[ -f .env ]]; then set -a; . ./.env; set +a; fi
export SHIYE_DATABASE_URL="postgresql://shiye@127.0.0.1:$PGPORT_LOCAL/shiye"
export SHIYE_DATA_DIR="$RUN/data"
SHIYE=(uv run --no-sync shiye)

pg_up() {
  if [[ ! -f $RUN/pg/PG_VERSION ]]; then
    initdb -D "$RUN/pg" -U shiye -A trust -E UTF8 --locale=C >/dev/null
  fi
  pg_ctl -D "$RUN/pg" status >/dev/null 2>&1 || \
    pg_ctl -D "$RUN/pg" -l "$RUN/pg.log" -w -o "-p $PGPORT_LOCAL -c listen_addresses=127.0.0.1 -c unix_socket_directories=''" start >/dev/null
  psql -h 127.0.0.1 -p "$PGPORT_LOCAL" -U shiye -d postgres -tAc "select 1 from pg_database where datname='shiye'" | grep -q 1 || \
    createdb -h 127.0.0.1 -p "$PGPORT_LOCAL" -U shiye shiye
}
alive() { [[ -f $RUN/$1.pid ]] && kill -0 "$(cat "$RUN/$1.pid")" 2>/dev/null; }
start() { alive "$1" || { nohup .venv/bin/shiye "$1" >>"$RUN/$1.log" 2>&1 & echo $! >"$RUN/$1.pid"; }; }
stop() { if alive "$1"; then kill "$(cat "$RUN/$1.pid")"; for _ in {1..50}; do alive "$1" || break; sleep 0.1; done; fi; rm -f "$RUN/$1.pid"; }
up() {
  [[ -x .venv/bin/shiye ]] || uv sync --all-groups --extra semantic
  pg_up; "${SHIYE[@]}" migrate; start api; start worker
  for _ in {1..60}; do curl -fsS --noproxy '*' "http://127.0.0.1:$SHIYE_PORT/v1/ready" 2>/dev/null && { echo; return; }; sleep 0.25; done
  echo "未就绪，查看 $RUN/api.log 与 $RUN/worker.log" >&2; exit 1
}
down() { stop api; stop worker; [[ ! -f $RUN/pg/PG_VERSION ]] || pg_ctl -D "$RUN/pg" -m fast stop >/dev/null 2>&1 || true; }
case "${1:-}" in
  up) up ;;
  down) down ;;
  restart) stop api; stop worker; up ;;
  pair) "${SHIYE[@]}" pair-code ;;
  status) for s in api worker; do alive $s && echo "$s 运行中" || echo "$s 未运行"; done ;;
  reset) down; rm -rf "$RUN/pg" "$RUN/data"; up ;;
  run) shift; exec "${SHIYE[@]}" "$@" ;;
  psql) exec psql "$SHIYE_DATABASE_URL" ;;
  logs) tail -n 50 -F "$RUN/api.log" "$RUN/worker.log" ;;
  *) sed -n 2,4p "$0"; exit 2 ;;
esac
