#!/usr/bin/env bash
# 在目标 Linux 宿主机执行；脚本不安装 Docker，不修改防火墙。
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")"
if [[ "$(uname -s)" != Linux ]]; then
  echo '请在目标 Linux 宿主机执行，不支持用 Docker Desktop 监控 Windows/macOS。' >&2
  exit 1
fi
command -v docker >/dev/null || { echo '请先安装 Docker Engine 和 Compose v2。' >&2; exit 1; }
docker compose version >/dev/null
docker info >/dev/null
if docker info --format '{{json .SecurityOptions}}' | grep -q rootless; then
  echo '本方案需要 rootful Docker，不支持 rootless 模式。' >&2
  exit 1
fi
# 防止缺失的文件被短语法挂载自动创建为目录。
for path in /etc/passwd /etc/group /etc/localtime /etc/os-release /proc /sys /var/log /run/dbus /var/run/docker.sock; do
  [[ -e "$path" ]] || { echo "缺少官方方案所需路径：$path" >&2; exit 1; }
done
export NETDATA_HOSTNAME="${NETDATA_HOSTNAME:-$(hostname)}"
compose=(docker compose --project-name netdata -f docker-compose.yml)
case "${1:-up}" in
  up|update)
    # 创建宿主机持久化目录；当前用户需有权限，或提前用 sudo mkdir -p 创建。
    mkdir -p -- /data/monitor/netdata/{netdataconfig,netdatalib,netdatacache}
    # 更新需显式执行本脚本；不会自动定期升级。
    "${compose[@]}" config --quiet
    "${compose[@]}" pull
    "${compose[@]}" up -d
    "${compose[@]}" ps
    echo '已启动。请核验 http://127.0.0.1:19999/api/v1/info 和宿主机指标。'
    ;;
  down) "${compose[@]}" down ;; # 保留数据卷
  status) "${compose[@]}" ps ;;
  logs) "${compose[@]}" logs --tail=100 -f ;;
  config) "${compose[@]}" config --quiet ;;
  *) echo "用法：bash deploy.sh {up|update|down|status|logs|config}" >&2; exit 2 ;;
esac
