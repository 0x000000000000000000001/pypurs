# Repository tools

Scripts under `tools/` power building, static verification, documentation sync, sibling `pypurs-*` library management, and end-to-end testing.

## `tools/build/`

- `bundle.mjs`: bundles `output/Main/index.js` into the standalone Node.js host `bin/pypurs.js` via `esbuild`.
- `build-native.sh`: builds the autonomous native Rust binary `bin/pypurs-native` via `purust` and `cargo --release`.
- `fetch-native-deps.mjs`: fetches pinned `purust-*` native-host support libraries for CI builds.
- `clean.mjs`: removes generated build directories (`output/`, `.pypurs-cache/`, `.mu-cache/`).

## `tools/check/`

- `check-toolchain.mjs` & `toolchain.json`: verifies pinned `mu` and `purescript-backend-optimizer` checkouts.
- `check-conventions.mjs`, `conventions-rules.mjs`, `conventions-baseline.json`: enforces 9-layer import rules, module headers, size limits, 1-to-1 `.js`/`.rs` host FFI parity, and zero em-dashes.
- `check-docs.mjs`: checks links, anchors, reachability from `docs/index.md`, English-only prose, and zero em-dashes.
- `check-output-identity.mjs`: verifies byte-for-byte identical output between `bin/pypurs.js` and `bin/pypurs-native`.
- `check-python-quality.mjs`: runs `ruff check` and `py_compile` on runtime, FFI, and example outputs.
- `check-shell.sh`: validates all shell scripts (`install.sh`, `bin/pypurs`, `tools/*/*.sh`) with `sh -n`/`bash -n` and `shellcheck`.
- `check-commit-msg.mjs`: validates Conventional Commits formatting on pull requests.
- `private-corpus-gate.mjs`: dispatches and verifies sanitized external private-corpus validation.

## `tools/docs/`

- `docs-source-map.mjs`: generates and checks `docs/compiler/source-map.md` from `src/**/*.purs` headers.
- `gen-readme-charts.mjs`: generates and checks the 9 Neon DSO dark SVG charts under `docs/assets/` and stamps `?v=<sha8>` hashes in `README.md`.
- `sync-docs.mjs`: synchronizes `package.json` version and pinned `bootstrap-sources.json` revisions across source, Nix, installer, README, and docs.

## `tools/libs/`

- `libraries-manifest.json`: inventory of all 58 `pypurs-*` library ports and their test entrypoints.
- `init-pypurs-libs.mjs`: initializes sibling `pypurs-*` repos with dual `upstream` / `origin` remotes.
- `fetch-pypurs-libs.mjs`: clones pinned `pypurs-*` revisions for CI or fresh machines.
- `verify-remotes.mjs`: verifies clean git trees and exact `upstream` + `origin` remotes across all 58 ports.
- `format-packages.mjs`: checks or formats `.py` FFI files across all 58 `pypurs-*` libraries with `ruff`.
- `update-bootstrap-revs.mjs`: records current local `HEAD` SHAs of all 58 `pypurs-*` repos into `bootstrap-sources.json`.
- `push-all.mjs`: pushes all 58 `pypurs-*` repos to `origin` (supports `--dry-run`).

## `tools/test/`

- `run-passing.mjs` & `passing-fixtures.mjs`: runs all 322 active upstream PureScript compiler fixtures in modular, bundle, and `--dev` modes across Python 3.12 & 3.13 (supports parallel workers and `--shard K/N`).
- `run-library-tests.mjs`: runs `pytest` and `Test.Main` (modular + bundle) across all 58 `pypurs-*` ports (supports `--shard K/N` and `--bin`).
- `release-smoke.mjs`: end-to-end smoke test covering CLI flags, `init`, `install.sh --from-file`, idiomatic FFI, and examples.
- `self-compile-corpus.mjs`: compiles large multi-module graphs in Release and `--dev` and validates every emitted `.py` file with `py_compile` and `ruff check`.
- `ci-benchmark-guard.mjs` & `bench-guard-config.mjs`: runs the 150-benchmark `polypurs` Layer 1 invariant and Layer 2 performance regression guardrails.
