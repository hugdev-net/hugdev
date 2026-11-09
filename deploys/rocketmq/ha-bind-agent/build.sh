#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")"
mvn -B clean package "$@"
printf '\nAgent JAR: %s/target/ha-bind-agent-1.0.0.jar\n' "$PWD"
