#!/usr/bin/env bash
# Stop and remove the Qwen4-35B-A3B stack.
set -euo pipefail
cd "$(dirname "$0")"
docker compose down
echo "stop.sh: stack stopped. Weights and kernel caches are untouched."
