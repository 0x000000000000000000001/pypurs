# Changelog

All notable changes to `pypurs` will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [1.2.1] - 2026-12-30

### Fixed

- **Python FFI transitive module reachability (`Main.Selection` and `Pypurs.Frontend.Compile`):**
  - Module selection (`Main.Selection.selectModules`) and embedded `mu` frontend pre-pruning (`Pypurs.Frontend.Compile`) now walk both PureScript `import` edges and Python FFI cross-module references (`m_<Mod>`, `f_<Mod>`, and `sys.modules["..."]` via `Pypurs.Analysis.PurlogDemand.FfiScan` and `Pypurs.Foreign.PyFiles`) transitively.
  - Prevents PureScript modules referenced solely from sibling or `--ffi-dir` `.py` FFI files (and their transitive dependencies) from being pruned before optimization in both `--release` and `--dev` builds, with regression coverage in [`tests/codegen/purlog-demand.mjs`](tests/codegen/purlog-demand.mjs).

### Changed

- **CI benchmark guardrails and universal calibrator:**
  - Upgraded [`tools/test/ci-benchmark-guard.mjs`](tools/test/ci-benchmark-guard.mjs) and [`tools/test/bench-guard-config.mjs`](tools/test/bench-guard-config.mjs) to interleave `polypurs`'s shared C11 multi-profile probe (`cpu_alu` + `mem_alloc`), enforce unified Layer-1 code-size and Layer-2 normalized thresholds, and support conditional Pass-2 paired interleaved ABBA escalation (`--base-compiler` + `--ab-on-alert`).
  - Wired 100% README-driven `polypurs` CI coverage (`core`, `core-extra`, `extended`, and blocking README sync check) into `.github/workflows/check.yml`, pinning `polypurs` `2a555e3`.

## [1.2.0] - 2026-12-30

### Added

- **`Purlog.Demand` release reachability, export pruning, and `StubCache` v2:**
  - Integrated whole-program `Purlog.Demand` reachability analysis (`Pypurs.Analysis.PurlogDemand` and `Pypurs.Analysis.PurlogDemand.FfiScan`, pinning `purlog` v0.1.0) to prune dead exports and unreachable code in release builds.
  - Upgraded modular stub caching to `StubCache` v2 with dedicated regression coverage ([`tests/codegen/purlog-demand.mjs`](tests/codegen/purlog-demand.mjs)).
- **Opt-in persistent Unix-socket build daemon (`--daemon`, `PYPURS_DAEMON=1`, `pypurs daemon start|stop|status`):**
  - Strictly opt-in by default (zero background processes spawned without `--daemon` or `PYPURS_DAEMON=1`; `PYPURS_DAEMON=1` is ignored under `CI=true`, `--no-daemon`, or `--watch`, and `--daemon` is mutually exclusive with `--watch`).
  - Per-binary Unix socket `/tmp/pypurs-daemon-<uid>-<hash>.sock` keyed on `(exe, size, mtime)` with `0o600` permissions, detached `setsid` auto-start, `SIGINT`/`SIGTERM` socket cleanup, configurable idle auto-shutdown (`PYPURS_DAEMON_IDLE_SECS`, default `1800` s = 30 min, `0` disables), and transparent local fallback on non-Unix or Node.js (`pypurs.js`) hosts.
  - Warm in-memory caches capped at 4 workspaces LRU: pruned Spago workspace discovery (`Pypurs.Frontend.Compile` with `ModuleNotFound` fallback), content-addressed `WarmMuCache` interfaces in `mu`, in-memory `StubCache` / `CachedMeta`, signature-validated `CacheIndex` RAM cache (`Pypurs.Build.CacheBin`), persistent `GlobalPool` worker pool with async `purmeta` cleanup, and parallel proven-hit publishing (`Pypurs.Build.ModuleCache`).
  - Hardened long-lived Rust caches (`PACK_CACHE` `(path, mtime, len)` validation, `CREATED_DIRS` `is_dir()` re-check, `mkdirAndWriteIfChanged` `NotFound` recovery) for seamless recovery after external `rm -rf output`.
  - Non-intrusive discoverability `tip:` on interactive TTY stderr when a non-daemon local build exceeds 250 ms (suppressed under `-q`, `--json-errors`, `--profile-build`, `--no-daemon`, `--watch`, non-TTY pipes, and `CI=true`).
  - Dedicated parity and lifecycle suite [`tests/codegen/daemon.mjs`](tests/codegen/daemon.mjs) verifying byte-for-byte parity vs cold CLI across no-op, literal edit, structural edit, FFI `.py` edit, module add/remove, type error + recovery, `--dev`/`--release`/`--bundle-only` switches, external `rm -rf output`, auto-start, LRU cap, idle auto-shutdown, JS host fallback, and PTY `tip:` behavior.
  - Measured Apple M4 Pro latencies (`pypurs-native`): `examples/task-list-api` (162 modules) drops to **`3.7 - 4.9 ms`** no-op (`5.6x - 6.4x`) and **`36 - 43 ms`** 1-file edit; `b8x` (2,711 workspace / 1,287 reachable) drops to **`5.5 - 5.6 ms`** no-op (`14.8x - 14.9x`) and **`~101 ms`** (`--dev`) / **`~129 ms`** (`--release`) 1-file edit.
- **New and generalized optimization passes:**
  - Added `RefScalarize` (`PyPass`) to scalarize local mutable reference cells in loops.
  - Generalized `ThunkFusion`, `CountedEndoFusion`, `ArrayLoops`, `TcoRecordOpt`, and `Peephole` across types (`Int`, `Number`, `String`, `Boolean`, `Record`, ADT, `newtype`), validated with 5-matrix multi-type, IEEE-754, and adversarial regression tests.
- **Native macOS arm64 thin LTO:** enabled thin LTO via rustc `ld64.lld` in `tools/build/build-native.sh`.

### Changed

- **Rebased PBO and `mu` toolchain pins:** pinned `purescript-backend-optimizer` (`748413e`) and `mu` (`d038385`) across `tools/check/toolchain.json`, `bootstrap-sources.json`, `flake.nix`, and CI workflows.

### Fixed

- **`Int32Range` soundness hardening:** preserved post-branch control-flow ranges, `wrap32` wraparound semantics, widened loop bounds, and unbounded intervals, with dedicated soundness regressions ([`tests/codegen/int32range-soundness.mjs`](tests/codegen/int32range-soundness.mjs), [`tests/codegen/diff-fuzz-regressions.mjs`](tests/codegen/diff-fuzz-regressions.mjs)).
- **Runtime and FFI correctness:** fixed lone UTF-16 surrogate handling, `Node.Process` exit codes (`setExitCode`), `Number.pow`, `String.trim`, and hardened `ST.Partial` indexing.
- **Optimizer soundness (`TastPass` and `PyPass`):** preserved binder identifiers in `floatCommonBranchAbs` and `let` renaming; closed 7 soundness edge cases across Int32, IEEE-754, aliasing, and `ClosedRegion`; hardened hygiene, laziness, mutation safety, UCS-4 folding, and strictness.

## [1.1.0] - 2026-12-25

### Added

- **Full typed-IR (`Pypurs.TastPass.*`) optimization pipeline (27 modules, 10 architectural layers):**
  - Cross-module `StaticDicts` propagation in modular binary cache v4 (`Pypurs.Build.ModuleCache`), pure-FFI metadata (`Pypurs.Foreign.PureFfi`), dictionary specialization, monad/fold/stream deforestation, mutual-recursion TCO lowering, and topological tuple compaction.
- **Closed-region lowering & new `PyPass` passes:**
  - `Pypurs.CodeGen.ClosedRegion` for flat scalar lowering of closed PureScript sub-expressions without closure allocation.
  - `Pypurs.PyPass.Int32Range` and `Int32Range.Guard` for sound guarded Int32 wrapping (avoiding 3-bigint heap allocations on CPython 3.13) and IEEE-754-exact pure ternary-assignment CSE.
  - `Pypurs.PyPass.InlineLeaf`, `Pypurs.PyPass.SubscriptCse`, `Pypurs.PyPass.Peephole`, and `Pypurs.PyPass.TcoRecordOpt.NestedState`.
  - Direct stdlib intrinsics for `Data.Traversable.traverseArrayImpl`, `Data.Array` loops, `Control.Monad.Rec.Class.tailRecM`, `Data.String.CodePoints`, and 3-way `Ord` compare/`min`/`max` fusion.
- **Parallel codegen & early cutoff:**
  - Multi-threaded worker pool (`Main.Generate.Worker`) across independent modules, cutting cold and incremental compilation times on both Release and `--dev`.
- **Complete `polypurs` Python coverage (`153/153` across all 3 columns):**
  - Stabilized all 3 diagnostic suites (`ArrayIndexing`, `JsonDecoding`, `JsonTypedAst`) across pure PureScript, FP Python FFI, and imperative Python FFI (151 Stable + 2 WIP, zero empty cells, 100% exact oracles and SHA-256 fingerprints).

### Changed

- **Runtime performance (Apple M4 Pro, CPython 3.13):**
  - 150 in-process benchmarks dropped from `1,419.26 ms` to **`808.68 ms`** (`-43.0%`), beating hand-written imperative Python FFI (`896.93 ms`) and `2.57x` ahead of hand-written FP Python FFI (`2,082.29 ms`).
  - Full 151 Stable suite (including the 3 diagnostic suites): **`1,504.66 ms`** (`3.18x` faster than FP Python FFI `4,786.13 ms`, within `1.14x` of imperative Python FFI `1,318.83 ms`).
- **Compilation speed (Apple M4 Pro, Rust native binary):**
  - `b8x` (2,711 modules, cold + 3 incremental edits): Release dropped from `10.79 s` to **`8.12 s`** (`-24.7%`, faster than `iris` `9.79 s`); `--dev` dropped from `4.90 s` to **`3.37 s`** (`-31.2%`).
  - 10 cold projects: Release dropped from `14.50 s` to **`10.90 s`** (`-24.8%`); `--dev` dropped from `9.64 s` to **`6.57 s`** (`-31.9%`).
- **`pypurs-exceptions`:** lazy traceback formatting and idiomatic uncurried FFI (`f1a9b4a`).

## [1.0.0] - 2026-12-24

### Added

- **Autonomous PureScript-to-Python 3.12+ compiler (`bin/pypurs-native` and `bin/pypurs.js`):**
  - Embedded `mu` frontend (zero external `purs` or Node.js required) and TAST `purescript-backend-optimizer`.
  - Byte-for-byte identical output verified between JS host (`bin/pypurs.js`) and native Rust host (`bin/pypurs-native`, compiled via `purust`) across examples, 10 cold projects, and `b8x` (1,290 emitted `.py` files).
  - Modular binary cache v3 (`output/.pypurs-cache/`) with `StubCache` early cutoff and targeted `__pycache__/<stem>.*.pyc` invalidation on changed writes.
  - Complete CLI: `init`, `--main`, `--release`, `--dev`, `--bundle`, `--bundle-only`, `--watch`, `--spago`, `--spago-test`, `--from-corefn`, `--output`, `--no-cache`, `--strict`, `--json-errors`, `--profile-build`, and `--verbose`.
- **Typed Python 3.12+ codegen and general `PyPass` optimization pipeline:**
  - Tuple ADT ABI (tagged tuples for sum types, untagged tuples for product types, 0-arity singletons, zero class allocation overhead).
  - Zero-IIFE statement hoisting, exact Int32 arithmetic with ring-homomorphism elision and bounded float64-to-Int32 multiplication, direct `while True:` TCO loops, direct `_e` Effect workers, and native `ST` / `Effect` loop lowering.
  - General stdlib intrinsics (`Data.Show`, `Data.Enum`, `Data.String.CodeUnits`, `Data.String.Common`, `Data.Array`, `Data.Array.ST`, `Data.Functor`, `Data.Foldable`, `Control.Monad.ST.Internal`).
  - General `PyPass` pipeline (`FreezeLoopCaptures`, `LambdaLift`, `SelfTailRec`, `MaybeDeforest`, `TcoRecordOpt`, `LoopOpt` with `ScalarInduction`/`ThunkFusion`/`tryAdditiveCountLoop`, `DeadLocal`), validated across multiple types (`Int`, `Number` IEEE-754, `String` UTF-16, `Boolean`, `Record`, ADT, `newtype`).
- **Idiomatic Python 3.12+ FFI & zero-dependency stdlib runtime:**
  - Direct binding of ordinary Python `def`, PEP 695 generics, `Effect`, `EffectFnN`, `async def` `EffectFnAff` on `asyncio` with `asyncio.CancelledError` cancellation, and `@pypurs_export`.
  - Complete suite of **58** `pypurs-*` core library ports (zero PyPI dependencies, dual `upstream`/`origin` remotes, 100% passing on Python 3.12 and 3.13 in modular and bundle modes).
- **Examples, benchmarks, CI/CD, and distribution:**
  - Runnable examples: `hello-world`, `hello-ffi`, `uv-packages-ffi`, `ai-ml-numpy-torch`, and end-to-end HTTP + SQLite `task-list-api`.
  - Official `polypurs` integration (150 pure + 148 FP FFI + 148 imperative FFI + 4 Extended + `b8x` + 10 cold projects, 100% exact oracles; `pypurs` beats hand-written FP Python FFI by `1.46x` on CPython 3.13).
  - Tier-1 GitHub Actions workflows (`check.yml`, `release.yml`, `publish.yml` with Sigstore build provenance and OIDC npm publishing), `install.sh` (SHA-256 verified), `flake.nix`, `shell.nix`, and full documentation (`docs/*.md` + Neon DSO SVG charts).
