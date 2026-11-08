#!/usr/bin/env bash
# Optional: export RMQ_CONF_DIR when installed outside /etc/rocketmq.
set -Eeuo pipefail
BASE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
exec bash "$BASE/../common/service.sh" status "$@"
