#!/usr/bin/env bash
# Ubuntu 22.04：普通 sudo 用户直接运行 bash install.sh，无需切换 root。
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")"

if [[ $(uname -s) != Linux ]]; then
  echo '请在 Ubuntu 22.04 宿主机执行。' >&2; exit 1
fi
source /etc/os-release
[[ $ID == ubuntu && $VERSION_ID == 22.04 ]] || {
  echo '此安装脚本仅面向 Ubuntu 22.04。' >&2; exit 1;
}
SUDO=()
if (( EUID != 0 )); then
  command -v sudo >/dev/null || { echo '需要 sudo 权限安装 Docker 和创建 /data 目录。' >&2; exit 1; }
  sudo -v
  SUDO=(sudo)
fi

# 使用 Ubuntu 仓库安装缺失的 Docker；不替换已有 Docker，也不执行远程 shell。
if ! command -v docker >/dev/null; then
  "${SUDO[@]}" apt-get update
  "${SUDO[@]}" apt-get install -y docker.io
  "${SUDO[@]}" systemctl enable --now docker
fi
DOCKER=("${SUDO[@]}" docker)
if ! "${DOCKER[@]}" compose version >/dev/null 2>&1; then
  "${SUDO[@]}" apt-get update
  # 不混装 Docker CE 的插件包与 Ubuntu 软件包。
  if dpkg-query -W -f='${Status}' docker-ce 2>/dev/null | grep -q 'install ok installed'; then
    "${SUDO[@]}" apt-get install -y docker-compose-plugin
  else
    "${SUDO[@]}" apt-get install -y docker-compose-v2
  fi
fi
"${DOCKER[@]}" info >/dev/null
if "${DOCKER[@]}" info --format '{{json .SecurityOptions}}' | grep -q rootless; then
  echo '此脚本使用系统级 rootful Docker，不配置 rootless 环境。' >&2; exit 1
fi

# 仅创建专用目录，不清空或递归修改已有数据库文件。
# 官方标准镜像默认使用 root；不硬编码其他 UID，也不使用 chmod 777。
BASE=/data/monitor/uptimekuma
"${SUDO[@]}" install -d -m 0750 "$BASE" "$BASE/data" "$BASE/data/logs"
compose=("${DOCKER[@]}" compose --project-name uptimekuma -f docker-compose.yml)
"${compose[@]}" config --quiet
"${compose[@]}" pull
"${compose[@]}" up -d
"${compose[@]}" ps
echo '已提交启动：http://127.0.0.1:3001；请按 README 检查健康状态并创建管理员。'
echo '应用日志：/data/monitor/uptimekuma/data/logs/uptime-kuma.log'
