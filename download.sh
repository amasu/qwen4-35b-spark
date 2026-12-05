#!/usr/bin/env bash
# Download the pinned Qwen4-35B-A3B NVFP4 snapshot to MODEL_DIR (host-side, resumable).
set -euo pipefail
cd "$(dirname "$0")"

if [ -f .env ]; then
  set -a
  # shellcheck disable=SC1091
  . ./.env
  set +a
fi

HF="${HF_BIN:-$HOME/.local/bin/hf}"
if [ ! -x "$HF" ]; then
  HF="$(command -v hf || true)"
fi
if [ -z "${HF:-}" ]; then
  echo "download.sh: hf CLI not found. Install it with:" >&2
  echo "  curl -LsSf https://hf.co/cli/install.sh | bash -s" >&2
  exit 1
fi

MODEL_ID="${MODEL_ID:-RadixArk/Qwen4-35B-A3B-NVFP4}"
MODEL_REVISION="${MODEL_REVISION:-7d83fac3c8f038eebf69d6373e332853fb5001a7}"
MODEL_DIR="${MODEL_DIR:-$HOME/models/Qwen4-35B-A3B-NVFP4}"

mkdir -p "$MODEL_DIR"
echo "download.sh: fetching $MODEL_ID @ $MODEL_REVISION -> $MODEL_DIR"
"$HF" download "$MODEL_ID" --revision "$MODEL_REVISION" --local-dir "$MODEL_DIR"

echo "download.sh: done. $(du -sh "$MODEL_DIR" | cut -f1) in $MODEL_DIR"
