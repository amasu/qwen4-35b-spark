#!/usr/bin/env bash
# Start the Qwen4-35B-A3B vLLM stack on bbf4.
# Includes GB10 unified-memory freeze protection and a ComfyUI coexistence guard.
set -euo pipefail
cd "$(dirname "$0")"

if [ -f .env ]; then
  set -a
  # shellcheck disable=SC1091
  . ./.env
  set +a
fi

UTIL="${GPU_MEMORY_UTILIZATION:-0.60}"
if [ "${ALLOW_HIGH_UTIL:-0}" != "1" ] && \
   awk -v u="$UTIL" 'BEGIN { exit !(u > 0.68) }'; then
  echo "start.sh: refusing GPU_MEMORY_UTILIZATION=$UTIL (> 0.68)." >&2
  echo "  On the 128 GB unified-memory GB10 this risks a host hard freeze." >&2
  echo "  Set ALLOW_HIGH_UTIL=1 to override." >&2
  exit 1
fi

MODEL_DIR="${MODEL_DIR:-$HOME/models/Qwen4-35B-A3B-NVFP4}"
MODEL_DIR="${MODEL_DIR/#\~/$HOME}"
if [ ! -f "$MODEL_DIR/config.json" ]; then
  echo "start.sh: weights missing at $MODEL_DIR/config.json" >&2
  echo "          run ./download.sh first (~43 GB)." >&2
  exit 1
fi

# ComfyUI lives on this node and holds ~25 GiB resident even when idle.
if docker ps --format '{{.Names}}' | grep -qx comfy-flux2; then
  if [ "${STOP_COMFY:-0}" = "1" ]; then
    echo "start.sh: stopping comfy-flux2 to free unified memory"
    docker stop comfy-flux2 >/dev/null
  else
    echo "start.sh: WARNING comfy-flux2 is running (~25 GiB resident)." >&2
    echo "          vLLM needs ~80 GiB; stop ComfyUI with STOP_COMFY=1 or docker stop comfy-flux2." >&2
  fi
fi

# Memory preflight: MemAvailable must cover the GPU slice plus 8 GiB of host headroom.
read -r _ TOT _ < <(grep '^MemTotal:' /proc/meminfo)
read -r _ AVAIL _ < <(grep '^MemAvailable:' /proc/meminfo)
NEED_GIB=$(awk -v t="$TOT" -v u="$UTIL" 'BEGIN { printf "%d", (t/1048576)*u + 8 }')
AVAIL_GIB=$((AVAIL / 1048576))
if [ "$AVAIL_GIB" -lt "$NEED_GIB" ] && [ "${ALLOW_LOW_MEM:-0}" != "1" ]; then
  echo "start.sh: only ${AVAIL_GIB} GiB available, need ~${NEED_GIB} GiB at util=$UTIL." >&2
  echo "          Stop the other model / ComfyUI, or set ALLOW_LOW_MEM=1 to try anyway." >&2
  exit 1
fi
echo "start.sh: memory ok (${AVAIL_GIB} GiB available, need ~${NEED_GIB} GiB)"

KERNEL_CACHE="${KERNEL_CACHE:-$HOME/.cache/qwen4-vllm}"
KERNEL_CACHE="${KERNEL_CACHE/#\~/$HOME}"
mkdir -p "$KERNEL_CACHE"/{vllm,flashinfer,triton}

# Drop page cache before boot: weight loading plus page cache has driven
# MemFree low enough to hard-freeze a GB10 even with MemAvailable OK.
sync
DROP_IMG=""
for img in busybox:1 alpine:latest; do
  if docker image inspect "$img" >/dev/null 2>&1; then DROP_IMG="$img"; break; fi
done
if [ -n "$DROP_IMG" ]; then
  docker run --rm --privileged "$DROP_IMG" \
    sh -c 'sync; echo 3 > /proc/sys/vm/drop_caches' \
    && echo "start.sh: dropped page cache" \
    || echo "start.sh: drop_caches failed (continuing anyway)" >&2
else
  echo "start.sh: no busybox/alpine image for cache drop; continuing" >&2
fi

docker compose up -d --wait

PORT="${PORT:-8000}"
echo
echo "Qwen4-35B-A3B serving at http://127.0.0.1:${PORT}/v1"
echo "Run ./tools/check.py to verify all capabilities."
