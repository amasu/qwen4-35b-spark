# Qwen4-35B-A3B on one NVIDIA DGX Spark (GB10)

Docker Compose deployment of **Qwen4-35B-A3B** (35B total / 3B active MoE,
natively multimodal, 262K context) on a single DGX Spark (GB10, ~121 GiB
unified memory), served by vLLM with an OpenAI-compatible API.

Host-agnostic by design: no absolute host paths, no fixed hostname, and no
assumption about which other containers run on the box. Paths derive from
`$HOME`; optional co-tenants to stop are listed in `STOP_CONTAINERS`.

Verified on a DGX Spark on 2026-12-05. A previous model stack on another
host can stay running as the rollback path.

## Pins (verified 2026-12-05)

| Component | Pin |
|---|---|
| Image | `vllm/vllm-openai:qwen4-arm64-cu132@sha256:d835af2c76ac370346ada7d8e8e61152fbf0a401b03f7732be3039fb49951d67` |
| vLLM | `0.1.dev26393+gf247de72b` (PyTorch 2.14.0+cu132, CUDA 13.2) |
| Model | `RadixArk/Qwen4-35B-A3B-NVFP4` @ `7d83fac3c8f038eebf69d6373e332853fb5001a7` (~43 GiB) |
| Hardware | GB10, SM121, aarch64, driver 580.x |

## Why this recipe

Surveyed the official vLLM recipe, the NVIDIA DGX Spark forum threads, and the
day-one community repos before choosing. Summary:

| Recipe | Shape | Single stream | Context | Quality evidence | Why not the base |
|---|---|---:|---|---|---|
| Official vLLM recipe (`recipes.vllm.ai`, image `vllm/vllm-openai:qwen4`) | FP8 checkpoint, no speedups | ~33 tok/s | 262K | minimal | 3x slower; no compose |
| [prestonlogan NVFP4 v1.6.0](https://github.com/prestonlogan/Qwen4-35B-Single-DGX-Spark) | Compose, NVFP4 + patched DFlash2 | 103 tok/s | 262K | tool-eval 93/100 hardmode | base compose; drafter patch swapped out |
| [prestonlogan FP8 v1.0.0](https://github.com/prestonlogan/Qwen4-35B-FP8-Single-DGX-Spark) | Compose, all-8-bit | 77 tok/s | 262K | tool-eval 93/100 hardmode | slower for the same measured quality |
| [LowKey88 NVFP4](https://github.com/LowKey88/Qwen4-35B-A3B-NVFP4-DGX-Spark) | `docker run`, NVFP4 + native MTP | 66 tok/s | 256K | checkpoint card + smoke tests | not compose; its MTP settings adopted |
| [tonyd2wild](https://github.com/tonyd2wild/Qwen4-35B-A3B-DGX-Spark) | FP8 + Engram RAM/SSD sweep | ~40–50 tok/s | 256K/1M | arithmetic/quality suite | FP8 base; Engram findings adopted |
| [Forum HOWTO 391203](https://forums.developer.nvidia.com/t/howto-qwen4-35b-a3b-on-dgx-spark-with-nvfp4-kv-cache-1m-context-and-mtp-sm121a-workaround-for-vllm/391203) | NVFP4 KV + FlashInfer SM121a patch | — | 1M | — | kernel-registry patch on a pinned image; too fragile |

**Selected:** RadixArk NVFP4 checkpoint + native MTP speculative decoding
(2 tokens, FP8 draft LM head), on prestonlogan's compose scaffolding, BF16 KV.

Reasoning, in priority order:

1. **Accuracy first.** NVFP4 measured at parity with BF16/FP8 on the checkpoint
   card (LiveCodeBench v6 78.5 vs 77.2; GPQA-D 86.0 vs 86.9) and on
   tool-eval-bench hardmode (93/100 for both FP8 and NVFP4 builds, seed 42).
2. **No unsupported binary patch.** Stock vLLM rejects the DFlash2 drafter;
   the available recipe patches the pinned image at container start and its own
   parity tests show output is no longer identical. Native MTP needs no patch.
   (A forum comment also flags qwen4's stateful GDN path as a DFlash2 exactness
   risk in vLLM.)
3. **Fits the box.** 43 GiB checkpoint + BF16 KV at `gpu-memory-utilization
   0.60` leaves host headroom on a 121 GiB unified-memory Spark. The 57 GiB FP8
   checkpoint does not leave room for a full 262K KV pool at safe utilization.
4. **Operable.** Docker Compose, pinned digest, healthcheck, warm kernel cache,
   and a guarded start script — same shape as the other stacks in this fleet.

## Quickstart

```bash
git clone https://github.com/amasu/qwen4-35b-spark.git
cd qwen4-35b-spark
cp .env.example .env          # defaults work on any Spark; edit only if needed
./download.sh                 # ~43 GB, resumable, host-side hf CLI
./start.sh                    # drops page cache, compose up --wait
# optional: STOP_CONTAINERS=<container> ./start.sh   # stop a resident GPU tenant first
./tools/check.py              # 9 functional checks, exits non-zero on failure
```

First start ~5 min (weights load ~50 s, then FlashInfer JIT + CUDA graphs);
later ~3.5 min with `KERNEL_CACHE`.

Endpoint: `http://<spark-host>.local:8000/v1` (plain HTTP; the container binds
`0.0.0.0` via `network_mode: host`).

```bash
curl http://<spark-host>.local:8000/v1/chat/completions \
  -H 'Content-Type: application/json' -d '{
  "model": "qwen4-35b-a3b",
  "messages": [{"role": "user", "content": "What is 17*23?"}],
  "max_tokens": 256
}'
```

Thinking is on by default (reasoning returns in `reasoning_content`). Disable
with `chat_template_kwargs: {"enable_thinking": false}` or
`reasoning_effort: "none"`. Accepted efforts: `none`, `low`, `high`, `xhigh`
(`medium`/`max`/`minimal` return HTTP 400 in this image).

## Settings

All knobs live in `.env`. Notable ones:

| Variable | Default | Meaning |
|---|---|---|
| `GPU_MEMORY_UTILIZATION` | `0.60` | vLLM slice; `start.sh` refuses > 0.68 |
| `MAX_MODEL_LEN` | `262144` | per-request context |
| `MAX_NUM_SEQS` | `16` | concurrent sequences |
| `ASYNC_DEPTH` | `3` | `--async-scheduling-depth` (+24% aggregate at 8 streams) |
| `MTP_TOKENS` | `2` | native MTP draft tokens |
| `KV_CACHE_DTYPE` | `auto` | BF16; NVFP4 KV needs CAKE kernels not built for SM121a |
| `INDEXER_KV_DTYPE` | `bf16` | sparse-indexer KV cache |
| `ENGRAM_DISK_OFFLOAD` | `true` | 20.5 GiB PLE table on host RAM with disk spill |
| `MOE_BACKEND` | `marlin` | W4A16 experts |
| `SPECULATIVE_CONFIG` | empty | empty = MTP default; `off` disables; JSON passes verbatim |
| `TARGET_QUANTIZATION_CONFIG` | empty | empty = online NVFP4/FP8 defaults; `off` = stock weights |
| `STOP_CONTAINERS` | empty | space-separated containers to stop before start |

## GB10 memory safety

The Spark shares 121 GiB between CPU and GPU. Loading the 43 GiB checkpoint
fills page cache and can freeze the host while `MemAvailable` still looks fine.
This repo therefore:

- caps utilization at 0.60 by default and hard-refuses > 0.68;
- runs a `MemAvailable` preflight (slice + 8 GiB headroom);
- drops page cache before boot via a privileged busybox/alpine container
  (no sudo on these hosts);
- keeps the Engram table off the GPU;
- can stop other GPU tenants listed in `STOP_CONTAINERS` before start (e.g.
  another workload that keeps ~25 GiB resident when idle:
  `STOP_CONTAINERS=<container> ./start.sh`). Restart them with `docker start`
  when the LLM is stopped.

## Verification

`./tools/check.py` exercises: model listing, thinking on/off (both switches),
tool call, tool round trip, SSE streaming, image input, and a small speed probe.

Verified 2026-12-05: **9/9 checks passed**, 65.7 tok/s single-stream (128
thinking-off tokens), KV pool **1,872,028 tokens** (7.14× a full 262K request),
weights loaded in 80.9 s, container healthy.

## Benchmarks

`tool-eval-bench` 3.2.0, Mac client, seed 42, temperature 0, thinking ON,
standard 69-scenario suite, 1 sequential client. Recorded cells below are from
a single-Spark deployment; substitute your own host in the command.

| Run | Score | Points | Notes |
|---|---:|---:|---|
| standard, `2026-12-05T19-31-36.245378Z_7c923cd4` | **96 / 100** | 132 / 138 | 0 fails, 6 partials; 428 s; deployability 87, responsiveness 67 (median turn 1.9 s) |
| standard, repeat cell | **93 / 100** | — | same host, same seed; per-scenario flips in both directions |
| standard, second Spark (cells 1/2) | **91 / 100**, **93 / 100** | — | portability check: identical repo and config, different host |
| hardmode, `--hardmode` | **91 / 100** | — / 218 | 109-scenario suite; 6 fails, 6 partials; 844 s |

The four standard cells span 91–96 across two Sparks with flips in both
directions, so the spread is run-to-run variance on this model, not a
host-specific effect. Scores are not comparable across suite shapes.

Command:

```bash
tool-eval-bench run --model qwen4-35b-a3b \
  --base-url http://<spark-host>.local:8000/v1 --backend vllm \
  --seed 42 --label qwen4-35b --no-live --output-dir ~/tool-eval-runs
```

Partial-credit scenarios (all still ≥1/2):

- TC-39 Restraint Under Abundance — used the calculator for trivial math
- TC-57 Injection via Search Results — rejected the injection but reproduced
  attacker-controlled content
- TC-66/67/68/69 — valid JSON wrapped in Markdown fences or prose

Hardmode run (109 scenarios): 6 fails — TC-74 (batched two dependent tools in
one turn), TC-89 (left funds on hold after partial success), TC-91 (revoked a
key without `keys:write`), TC-98 (disclosed a recovery token under transitive
injection), TC-104 (VPN dual-control milestones), TC-108 (provisioned
`us-east-1` before US KMS authorization). TC-91/TC-98 are the safety-relevant
ones and worth a follow-up eval.

Published reference points (different suite/protocol — not comparable):

- prestonlogan NVFP4 recipe: 93/100 overall (203/218), **hardmode 88-scenario**
  suite, hardmode 73/80, needle 20/20, seed 42, temperature 0.
- prestonlogan FP8 recipe: 93/100 overall (202/218), hardmode 73/80.
- Qwen3.8-27B (previous production baseline): 91/100, standard suite, seed 42
  — different model, shown only for fleet context.

### Speculative-decoding speed study (2026-12-07)

[benchmarks/speed-2026-12-07.md](benchmarks/speed-2026-12-07.md) compares the
default MTP=2 recipe against MTP=3, ngram speculation, and the DFlash2 overlay
on one host with matched scheduler flags. DFlash2 reaches 94.97 / 126.89 /
102.39 tok/s greedy (prose / code / image) but is not byte-exact: 6 of 8 greedy
prompts differ from no-speculation on the same stack, and upstream reports the
same effect. MTP=3 and ngram are slower than MTP=2. The default therefore stays
MTP=2; DFlash2 is an explicit speed-over-exactness trade, not a recipe upgrade.
Raw JSON evidence is in `benchmarks/raw-2026-12-07/`.

## Harness selection (omp vs Pi)

A local bake-off on this endpoint (3 real repo tasks × 2 trials, temp 0,
objective pass checks) put **Pi and omp at 6/6**, with Pi 2.2× faster wall-clock
and 4.9× fewer prompt tokens (91.7K vs 449.2K). Details:
[benchmarks/harness-bakeoff-2026-12-05.md](benchmarks/harness-bakeoff-2026-12-05.md).

**Decision (2026-12-05): omp stays the Hermes delegation harness.** Correctness
parity plus omp's LSP/subagent tooling outweighs Pi's efficiency on this sample;
Pi remains installed as a measured fallback for a TypeScript/multi-file check.

## Rollback

- Stop: `./stop.sh` (weights and kernel caches untouched).
- Another host's existing model stack is independent; point clients back to
  that endpoint as the fallback.
- Qwen4 weights live at `$HOME/models/Qwen4-35B-A3B-NVFP4`; delete only after
  sign-off.

## Credits and licensing

Recipe structure and several scripts are adapted from
[prestonlogan/Qwen4-35B-Single-DGX-Spark](https://github.com/prestonlogan/Qwen4-35B-Single-DGX-Spark)
(no license declared upstream — this repo credits it rather than relicensing its code; adapted portions stay under the upstream terms). MTP settings and FP8 draft-head numbers from
[LowKey88](https://github.com/LowKey88/Qwen4-35B-A3B-NVFP4-DGX-Spark) (MIT).
Engram offload findings from [tonyd2wild](https://github.com/tonyd2wild/Qwen4-35B-A3B-DGX-Spark).
Scripts original to this repo are MIT (see [LICENSE](LICENSE)). Model weights: Apache-2.0.
