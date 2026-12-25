#!/bin/sh
# 检查并修复 doubao_cli 的共享后台服务。
#
# 症状（实测多次）：doubao --type=service 陷进 [ShellAPIStorage] set failed,
# storage_error=5 的循环，一天能刷九万多行；新起的 doubao -p 前端连上它之后
# 只打十几行启动日志就彻底没有输出，最后被插件的静默看门狗判成卡死。
# 重启这个服务立刻恢复（实测同一条链路从 65s 降到 7.8s）。
#
# 用法：
#   sh scripts/heal-doubao-service.sh          # 只在检测到异常时才动进程
#   sh scripts/heal-doubao-service.sh --force  # 无条件重启服务
#   sh scripts/heal-doubao-service.sh --check  # 只看状态，不动任何东西

set -eu

APP_DIR="$HOME/Library/Application Support/doubao_cli/app/current"
LOG_DIR="$HOME/Library/Application Support/doubao_cli/logs/native"
TODAY_LOG="$LOG_DIR/doubao-$(date +%Y%m%d).log"
THRESHOLD=${THRESHOLD:-200}

mode="auto"
for arg in "$@"; do
  case "$arg" in
    --force) mode="force" ;;
    --check) mode="check" ;;
    -h|--help) sed -n '2,12p' "$0"; exit 0 ;;
  esac
done

service_pids() {
  pgrep -f "doubao --type=service" 2>/dev/null || true
}

orphan_handlers() {
  # 只认 doubao_cli 自己的那个：别的 Chromium/Electron 应用（Lark、Orca、ego）
  # 也有 crashpad_handler，瞎杀会出事。归属 PID 1 的才是漏下来的孤儿，会占住
  # crash-monitor socket。
  pgrep -P 1 -f "doubao_cli/app/current/sbox/audit/bin/crashpad_handler" 2>/dev/null || true
}

flood_count() {
  # 最近 5 分钟里 storage_error=5 的行数
  [ -f "$TODAY_LOG" ] || { echo 0; return; }
  # 日志里的时间戳是 MMDD/HHMMSS，不是 YYYYMMDD
  cutoff=$(date -v-5M +%m%d/%H%M%S 2>/dev/null || date -d '5 minutes ago' +%m%d/%H%M%S)
  # 日志行形如 [pid:tid:1225/101542.503148:ERROR:...]
  awk -v c="$cutoff" '
    match($0, /[0-9]{4}\/[0-9]{6}\.[0-9]+/) {
      ts = substr($0, RSTART, RLENGTH); sub(/\..*/, "", ts)
      if (ts >= c && /storage_error=5/) n++
    }
    END { print n+0 }
  ' "$TODAY_LOG"
}

pids=$(service_pids)
handlers=$(orphan_handlers)
flood=$(flood_count)

echo "共享后台服务 PID: ${pids:-（无）}"
echo "孤儿 crashpad_handler: ${handlers:-（无）}"
echo "最近 5 分钟 storage_error=5 次数: $flood"

if [ "$mode" = "check" ]; then
  if [ "$flood" -ge "$THRESHOLD" ]; then
    echo "结论：服务处于异常状态，建议执行 sh $0"
  else
    echo "结论：看起来正常"
  fi
  exit 0
fi

# 判据只看 storage_error 洪水：孤儿 handler 本身不致命，除非服务已经在刷错误
if [ "$mode" != "force" ] && [ "$flood" -lt "$THRESHOLD" ]; then
  echo "结论：没到阈值，不动任何进程"
  exit 0
fi

# 顺序：先送走孤儿（它们会攥着 socket），再杀服务让它自愈
for p in $handlers; do
  echo "kill -9 孤儿 crashpad_handler $p"
  kill -9 "$p" 2>/dev/null || true
done
for p in $pids; do
  echo "kill -9 后台服务 $p"
  kill -9 "$p" 2>/dev/null || true
done

sleep 5

if pgrep -f "doubao --type=service" >/dev/null 2>&1; then
  echo "新服务已拉起：$(pgrep -f 'doubao --type=service' | tr '\n' ' ')"
else
  echo "服务没有自动拉起，下次调用 doubao 时会重新起一个"
fi
exit 0
