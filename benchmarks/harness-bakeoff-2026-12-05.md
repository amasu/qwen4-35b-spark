# Harness bake-off — omp vs Pi on the Qwen4 endpoint (2026-12-05)

Question: does omp remain the right Hermes delegation harness for the local
Qwen4 stack, or does a challenger match its task success at materially lower
cost?

## Protocol

- Repo: a pristine subset of `0watch` (`api/`, `ml/`, `tests/`, `pyproject.toml`),
  copied fresh per cell.
- Tasks, 2 trials each, sequential, same endpoint, temperature 0, thinking high:
  1. **bug** — one test fails because `filter_quarantined` uses a closed interval
     `[start, end]`; fix the implementation, tests untouched.
  2. **refactor** — extract the membership predicate into `_in_window(observed_at,
     windows)` and call it from `filter_quarantined`; tests untouched.
  3. **tests** — add tests for naive-datetime normalization in
     `filter_quarantined`; implementation untouched.
- Acceptance is objective, not model-graded:
  - all cells: `pytest tests/test_feedback.py` exits 0
  - bug/refactor: tests tree hash unchanged
  - refactor: AST contains `_in_window` **and** a call to it inside
    `filter_quarantined`
  - tests: implementation hash unchanged, ≥2 new test functions, source mentions
    naive datetimes
- Metrics: wall time from the harness run plus vLLM `/metrics` token-counter
  deltas for the same model.

## Results

| Harness | Task | Pass | Wall mean | Prompt tokens mean | Gen tokens mean |
|---|---|---:|---:|---:|---:|
| omp | bug | 2/2 | 11.9 s | 80,104 | 636 |
| omp | refactor | 2/2 | 18.9 s | 54,401 | 1,348 |
| omp | tests | 2/2 | 49.8 s | 90,086 | 3,984 |
| Pi | bug | 2/2 | 8.7 s | 11,654 | 332 |
| Pi | refactor | 2/2 | 11.7 s | 11,647 | 646 |
| Pi | tests | 2/2 | 16.1 s | 22,554 | 969 |

Totals: omp 6/6, 161.2 s, 449,180 prompt + 11,934 generated tokens.
Pi 6/6, 73.0 s, 91,709 prompt + 3,893 generated tokens.

## Verdict

Both harnesses matched on objective correctness. Pi is **2.2× faster wall-clock**
and uses **4.9× fewer prompt tokens**; generated tokens are 3.1× lower. Under the
decision gate (“match pass rate with materially lower tokens/time”), Pi wins this
cell.

## Decision (2026-12-05): keep omp

Oussama chose to retain **omp** as the sole Hermes delegation harness. Rationale:
correctness parity on all 12 cells, omp's LSP/DAP and subagent tooling is load-
bearing for larger multi-file work, and a mid-stream migration buys little on a
3-task Python sample. Pi's efficiency advantage is recorded above but not
adopted; Pi stays installed as a measured fallback for a future TypeScript or
multi-file sample.

Caveats: three tasks in one Python repo, two trials, no multi-file/LSP-heavy
task where omp's LSP and subagent tooling could pay off. Re-run on a TypeScript
or multi-repo task before treating this as final.

Artifacts: `~/.hermes/cache/scratch/bakeoff/` — `results.tsv`, `driver.log`,
`prompts/`, `accept.py` retained; per-cell run directories were pruned after the
decision.

