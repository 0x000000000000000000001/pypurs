# Changelog

All notable changes to `pypurs` will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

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
