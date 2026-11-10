#!/usr/bin/env bash
# 公共初始化：普通 sudo 用户可直接运行安装脚本，不要求加入 docker 组。
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")"
BASE=/data/monitor/zabbix
if [[ $(uname -s) != Linux ]]; then
  echo '请在 Ubuntu 22.04 宿主机执行。' >&2; exit 1
fi
source /etc/os-release
[[ $ID == ubuntu && $VERSION_ID == 22.04 ]] || { echo '本脚本仅面向 Ubuntu 22.04。' >&2; exit 1; }
SUDO=()
if (( EUID != 0 )); then
  command -v sudo >/dev/null || { echo '需要 sudo 权限创建 /data 目录并管理 Docker。' >&2; exit 1; }
  sudo -v
  SUDO=(sudo)
fi
# Docker 属于主机基础设施：缺失时通过 Ubuntu 仓库安装，不覆盖已有 Docker。
if ! command -v docker >/dev/null; then
  "${SUDO[@]}" apt-get update
  "${SUDO[@]}" apt-get install -y docker.io
  "${SUDO[@]}" systemctl enable --now docker
fi
DOCKER=("${SUDO[@]}" docker)
if ! "${DOCKER[@]}" compose version >/dev/null 2>&1; then
  "${SUDO[@]}" apt-get update
  "${SUDO[@]}" apt-get install -y docker-compose-v2
fi
"${DOCKER[@]}" info >/dev/null
if "${DOCKER[@]}" info --format '{{json .SecurityOptions}}' | grep -q rootless; then
  echo '本方案要求系统级 rootful Docker。' >&2; exit 1
fi
