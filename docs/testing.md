# Testing guide

`pypurs` validates compiler correctness across six independent test layers:

## 1. Golden tests (`npm run test:golden`)

Verifies exact generated Python output snapshots for representative PureScript constructs (ADTs, records, TCO, type classes, FFI wrappers, bundles) under `tests/golden/`.

## 2. Codegen and multi-type optimization tests (`npm run test:codegen`)

Runs all Node test suites under `tests/codegen/**/*.mjs`, including:

- End-to-end compilation and execution of modular, `--bundle-only`, and `--dev` builds.
- Modular binary cache v3 hit/miss/early-cutoff and targeted `.pyc` invalidation tests (`tests/codegen/cache-v2.mjs`).
- Multi-type semantics-preservation tests (`tests/codegen/optimizations-multitype.mjs`) verifying every general optimization pass across `Int` (32-bit overflow, negative division, bit-ops), `Number` (`NaN`, `-0.0`, `±inf`, non-associativity), `String` (ASCII, BMP, astral emojis/surrogates), `Boolean`, `Record` (aliasing, nested updates), ADT, `newtype`, and deep TCO (`> 100,000` iterations).
- JS host (`bin/pypurs.js`) vs Rust native (`bin/pypurs-native`) byte-for-byte output identity checks.

## 3. Upstream PureScript passing fixtures (`npm run test:passing`)

Compiles and executes all 322 active upstream PureScript compiler fixtures under `tests/passing/`:

```bash
node tools/test/run-passing.mjs --mode both --all-pythons -j 4
node tools/test/run-passing.mjs --dev --mode modular --all-pythons -j 4
```

## 4. Sibling library suites (`npm run test:libraries`)

Runs `pytest` (when present) and compiles + executes `Test.Main` in modular and `--bundle-only` modes across all 58 `pypurs-*` libraries on Python 3.12 and 3.13:

```bash
node tools/test/run-library-tests.mjs --all
```

## 5. Examples, smoke tests, and self-compile corpus

```bash
npm run test:smoke
node examples/task-list-api/test.mjs --bin bin/pypurs-native
node tools/test/self-compile-corpus.mjs --bin bin/pypurs-native
```

## 6. Benchmark guardrails (`npm run test:bench-guard`)

Compiles and validates all 150 `polypurs` benchmarks (exact oracles, `--profile-build` integrity, structural codegen sentinels, and calibrated compile/runtime ceilings).
