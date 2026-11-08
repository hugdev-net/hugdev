#!/usr/bin/env bash
set -Eeuo pipefail
BASE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
export SCENARIO=three-node-ha
exec bash "$BASE/../common/install.sh" "$@"
