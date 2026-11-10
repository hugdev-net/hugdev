#!/usr/bin/env bash
# 普通用户执行：bash install-server.sh；需要时由公共脚本调用 sudo。
set -euo pipefail
source "$(dirname -- "${BASH_SOURCE[0]}")/common.sh"
"${SUDO[@]}" install -d -m 0755 "$BASE/server" "$BASE/server/postgres"
# 官方 Alpine 镜像的 zabbix 用户为 UID 1997；仅初始化专用目录，不递归改已有数据权限。
"${SUDO[@]}" install -d -o 1997 -g 1995 -m 0750 "$BASE/server/data"
"${SUDO[@]}" install -d -o 1997 -g 1995 -m 0750 "$BASE/server/data/export" "$BASE/server/data/snmptraps"
"${SUDO[@]}" install -d -m 0700 "$BASE/secrets"
ENV_FILE="$BASE/secrets/server.env"
if ! "${SUDO[@]}" test -f "$ENV_FILE"; then
  # 随机密码只在首次安装生成；重跑保留，避免与已初始化数据库不一致。
  password=$(od -An -N32 -tx1 /dev/urandom | tr -d ' \n')
  printf 'DB_PASSWORD=%s\n' "$password" | "${SUDO[@]}" tee "$ENV_FILE" >/dev/null
  "${SUDO[@]}" chmod 0600 "$ENV_FILE"
  unset password
fi
compose=("${DOCKER[@]}" compose --project-name zabbix-server --env-file "$ENV_FILE" -f compose.server.yml)
"${compose[@]}" config --quiet
"${compose[@]}" pull
"${compose[@]}" up -d
"${compose[@]}" ps
echo '服务已提交启动，首次数据库初始化需要时间。界面：http://127.0.0.1:8080'
echo '请检查日志并完成 README 中的登录、改密和探针主机配置。'
