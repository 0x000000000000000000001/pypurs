# Benchmark protocol

`pypurs` uses the universal multi-runtime [`polypurs`](https://github.com/0x000000000000000000001/polypurs) suite as its official performance baseline and CI regression guardrail.

## Core principles

1. **Generality (zero overfitting):** every optimization pass in `pypurs` is a general, semantics-preserving transformation verified across multiple types (`Int`, `Number`, `String`, `Boolean`, `Record`, ADT, `newtype`, and IEEE-754 edge cases).
2. **Exact oracle validation:** every benchmark validates its exact deterministic output against `polypurs/bin/benchmark/cases.json` on every run (`150/150` in-process pure, `148/148` FP Python FFI, `148/148` imperative Python FFI).
3. **3-process validated medians:** official runtime measurements run 3 independent OS processes sequentially on an idle Apple M4 Pro (CPython 3.13) via `polypurs/bin/pypurs/campaign.py` and take the per-test median.
4. **3-round compilation medians:** official compilation measurements (`b8x` 2,711 modules and 10 cold projects) run 1 warmup round plus 3 measured rounds via `b8x_compile_bench.py` and `compile_bench.py`, asserting JS host == Rust native byte-for-byte output identity on every project.

## Official M4 Pro `v1.0.0` baselines

| Suite | Metric | Value |
| --- | --- | --- |
| Core runtime (148 Stable matched, CPython 3.13) | `pypurs` pure PureScript | **1,376.97 ms** (`6.11x` /JS, `190.52x` /C) |
| Core runtime (148 Stable matched, CPython 3.13) | Hand-written FP Python FFI | **2,010.03 ms** (`8.91x` /JS, `278.12x` /C) |
| Core runtime (148 Stable matched, CPython 3.13) | Hand-written imperative Python FFI | **899.76 ms** (`3.99x` /JS, `124.49x` /C) |
| Core runtime (150 in-process pure, CPython 3.13) | `pypurs` pure PureScript | **1,419.26 ms** (`6.11x` /JS, `194.50x` /C) |
| `b8x` compilation (2,711 modules, cold + 3 inc) | `pypurs` Release / `--dev` | **10.79 s** (`0.22x` /JS) / **4.90 s** (`0.10x` /JS) |
| 10 cold projects (JS == Native identity verified) | JS host / Rust Release / Rust `--dev` | **67.70 s** / **14.50 s** (`0.21x`) / **9.64 s** (`0.14x`) |

## CI guardrails

Run the local or CI guardrail script against a pinned `polypurs` checkout:

```bash
npm run test:bench-guard
```

It enforces both Layer 1 deterministic invariants (150/150 exact oracles, `--profile-build` integrity, structural codegen sentinels, `py_compile`) and Layer 2 runner-calibrated compile/runtime caps.
