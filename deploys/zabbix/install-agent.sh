#!/usr/bin/env bash
# 与服务端独立部署；本配置用于同一台 Ubuntu 的主动采集。
set -euo pipefail
source "$(dirname -- "${BASH_SOURCE[0]}")/common.sh"
"${SUDO[@]}" install -d -m 0755 "$BASE/agent/config"
"${SUDO[@]}" install -d -o 1997 -g 1995 -m 0750 "$BASE/agent/data" "$BASE/agent/log"
config="$BASE/agent/config/zabbix_agentd.conf"
if ! "${SUDO[@]}" test -f "$config"; then
  # 保留人工修改；StartAgents=0 禁用被动监听，不开放 10050。
  "${SUDO[@]}" tee "$config" >/dev/null <<'CONF'
LogType=file
LogFile=/var/log/zabbix/agent.log
LogFileSize=10
PidFile=/var/lib/zabbix/zabbix_agentd.pid
StartAgents=0
ServerActive=127.0.0.1:10051
Hostname=ubuntu22-host
RefreshActiveChecks=60
DenyKey=system.run[*]
CONF
  "${SUDO[@]}" chmod 0644 "$config"
fi
compose=("${DOCKER[@]}" compose --project-name zabbix-agent -f compose.agent.yml)
"${compose[@]}" config --quiet
"${compose[@]}" pull
"${compose[@]}" up -d
"${compose[@]}" ps
echo '探针已启动；请在 Web 中创建 ubuntu22-host 并关联 Linux by Zabbix agent active 模板。'
