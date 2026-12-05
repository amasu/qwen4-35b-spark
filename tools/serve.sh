#!/usr/bin/env bash
# Serve Qwen4-35B-A3B (NVFP4) on an NVIDIA DGX Spark (GB10) via `vllm serve`.
# Every knob comes from environment variables (see .env.example).
#
# Accuracy-first defaults (2026-12-05):
#   native MTP speculative decoding (2 tokens, FP8 draft head)
#   BF16 KV + bf16 sparse-indexer cache (nvfp4 KV needs CAKE kernels not built for sm_121a)
#   Engram (PLE) table offloaded to host RAM with disk spill
#   DFlash2 drafter is NOT used: stock vLLM rejects it and the available recipe
#   patches the pinned image at container start (unlicensed, parity not exact).
set -euo pipefail

MODEL_PATH="${MODEL_PATH:-/models/Qwen4-35B-A3B-NVFP4}"
SERVED_MODEL_NAME="${SERVED_MODEL_NAME:-qwen4-35b-a3b}"
HOST="${HOST:-0.0.0.0}"
PORT="${PORT:-8000}"
GPU_MEMORY_UTILIZATION="${GPU_MEMORY_UTILIZATION:-0.60}"
MAX_MODEL_LEN="${MAX_MODEL_LEN:-262144}"
MAX_NUM_SEQS="${MAX_NUM_SEQS:-16}"
ASYNC_DEPTH="${ASYNC_DEPTH:-3}"
MTP_TOKENS="${MTP_TOKENS:-2}"
KV_CACHE_DTYPE="${KV_CACHE_DTYPE:-auto}"
INDEXER_KV_DTYPE="${INDEXER_KV_DTYPE:-bf16}"
ENGRAM_DISK_OFFLOAD="${ENGRAM_DISK_OFFLOAD:-true}"
DISABLE_FLASHINFER_AUTOTUNE="${DISABLE_FLASHINFER_AUTOTUNE:-1}"
EXTRA_VLLM_ARGS="${EXTRA_VLLM_ARGS:-}"

# --- model target: local snapshot dir (mounted read-only), no hub access ---
if [ ! -f "$MODEL_PATH/config.json" ]; then
  echo "serve.sh: no config.json under $MODEL_PATH -- weights are not downloaded." >&2
  echo "          run ./start.sh once with HF_HUB_OFFLINE=0, or hf download manually." >&2
  exit 1
fi

args=(
  "$MODEL_PATH"
  --served-model-name "$SERVED_MODEL_NAME"
  --host "$HOST" --port "$PORT"
  --trust-remote-code
  --dtype bfloat16
  --kv-cache-dtype "$KV_CACHE_DTYPE"
  --gpu-memory-utilization "$GPU_MEMORY_UTILIZATION"
  --max-model-len "$MAX_MODEL_LEN"
  --max-num-seqs "$MAX_NUM_SEQS"
  --async-scheduling-depth "$ASYNC_DEPTH"
  --enable-auto-tool-choice
  --tool-call-parser qwen4
  --reasoning-parser qwen4
)

if [ -n "$INDEXER_KV_DTYPE" ]; then
  args+=(--attention-config.indexer_kv_dtype "$INDEXER_KV_DTYPE")
fi
if [ "$ENGRAM_DISK_OFFLOAD" = "true" ] || [ "$ENGRAM_DISK_OFFLOAD" = "1" ]; then
  args+=(--engram-config '{"disk_offload":true}')
fi
if [ "$DISABLE_FLASHINFER_AUTOTUNE" = "1" ] || [ "$DISABLE_FLASHINFER_AUTOTUNE" = "true" ]; then
  args+=(--disable-flashinfer-autotune)
fi

# Online weight quantization: NVFP4 weight-only on the GDN + shared-expert
# projections, FP8 per-channel on attention. Empty = recipe default.
if [ -z "${TARGET_QUANTIZATION_CONFIG:-}" ]; then
  TARGET_QUANTIZATION_CONFIG='{"targets":{"re:.*\\.linear_attn\\.(in_proj_qkvz|out_proj)$":"nvfp4_weight_only","re:.*\\.mlp\\.shared_expert\\.(gate_up_proj|down_proj)$":"nvfp4_weight_only","re:.*\\.self_attn\\.(qkv_proj|o_proj)$":"fp8_per_channel"}}'
fi
case "$TARGET_QUANTIZATION_CONFIG" in
  ""|off|none|false|0) ;;
  *) args+=(--quantization-config "$TARGET_QUANTIZATION_CONFIG") ;;
esac

if [ "${ENABLE_PREFIX_CACHING:-1}" = "1" ] || [ "${ENABLE_PREFIX_CACHING:-1}" = "true" ]; then
  args+=(--enable-prefix-caching)
fi
if [ -n "${MOE_BACKEND:-marlin}" ] && [ "${MOE_BACKEND:-marlin}" != "auto" ]; then
  args+=(--moe-backend "${MOE_BACKEND:-marlin}")
fi

# Speculative decoding. Empty = native MTP default; "off" disables it;
# any other value is passed verbatim as JSON.
if [ -z "${SPECULATIVE_CONFIG:-}" ]; then
  SPECULATIVE_CONFIG="{\"method\":\"mtp\",\"num_speculative_tokens\":${MTP_TOKENS},\"index_share_for_mtp_iteration\":true,\"draft_lm_head_quantization\":\"fp8\"}"
fi
case "$SPECULATIVE_CONFIG" in
  off|none|false|0) ;;
  *) args+=(--speculative-config "$SPECULATIVE_CONFIG") ;;
esac

if [ -n "$EXTRA_VLLM_ARGS" ]; then
  # Deliberate word split so .env can carry several flags in one string.
  read -r -a extra <<< "$EXTRA_VLLM_ARGS"
  args+=("${extra[@]}")
fi

echo "serve.sh: exec vllm serve ${args[*]}"
exec vllm serve "${args[@]}"
