# Benchmark protocol

`pypurs` uses the universal multi-runtime [`polypurs`](https://github.com/0x000000000000000000001/polypurs) suite as its official performance baseline and CI regression guardrail.

## Core principles

1. **Generality (zero overfitting):** every optimization pass in `pypurs` is a general, semantics-preserving transformation verified across multiple types (`Int`, `Number`, `String`, `Boolean`, `Record`, ADT, `newtype`, and IEEE-754 edge cases).
2. **Exact oracle validation:** every benchmark validates its exact deterministic output against `polypurs/bin/benchmark/cases.json` (plus SHA-256 fixture fingerprints for diagnostic suites) on every run (`153/153` pure, `153/153` FP Python FFI, `153/153` imperative Python FFI).
3. **3-process validated medians:** official runtime measurements run 3 independent OS processes sequentially on an idle Apple M4 Pro (CPython 3.13) via `polypurs/bin/pypurs/campaign.py`, `diagnostics.py`, and `extended_bench.py` and take the per-test median.
4. **3-round compilation medians:** official compilation measurements (`b8x` 2,711 modules and 10 cold projects) run 1 warmup round plus 3 measured rounds via `b8x_compile_bench.py` and `compile_bench.py`, asserting JS host == Rust native byte-for-byte output identity on every project.

## Official M4 Pro baselines

| Suite | Metric | Value |
| --- | --- | --- |
| Core runtime (151 Stable matched, CPython 3.13) | `pypurs` pure PureScript | **1,504.66 ms** (`4.42x` /JS, `60.10x` /C) |
| Core runtime (151 Stable matched, CPython 3.13) | Hand-written FP Python FFI | **4,786.13 ms** (`14.05x` /JS, `191.18x` /C) |
| Core runtime (151 Stable matched, CPython 3.13) | Hand-written imperative Python FFI | **1,318.83 ms** (`3.87x` /JS, `52.68x` /C) |
| Core runtime (150 in-process pure, CPython 3.13) | `pypurs` pure / imp. FFI / FP FFI | **808.68 ms** / **896.93 ms** / **2,082.29 ms** |
| Diagnostics (3 suites, CPython 3.13) | `ArrayIndexing` / `JsonDecoding` / `JsonTypedAst` | **73.55 ns/acc** / **26.51 ms** / **94.01 ms** |
| `b8x` compilation (2,711 modules, cold + 3 inc) | `pypurs` Release / `--dev` | **8.12 s** (`0.17x` /JS) / **3.37 s** (`0.070x` /JS) |
| 10 cold projects (JS == Native identity verified) | JS host / Rust Release / Rust `--dev` | **73.14 s** / **10.90 s** (`0.15x`) / **6.57 s** (`0.090x`) |

## CI guardrails

Run the local or CI guardrail script against a pinned `polypurs` checkout:

```bash
npm run test:bench-guard
```

It enforces both Layer 1 deterministic invariants (150/150 exact oracles, `--profile-build` integrity, structural codegen sentinels, `py_compile`) and Layer 2 runner-calibrated compile/runtime caps.
