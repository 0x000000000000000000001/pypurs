# Quality record (`v1.1.0`)

This record summarizes the empirical verification gates executed for `pypurs` `v1.1.0`.

## Compiler and static checks

- **PureScript compiler build (`src/`):** 124 modules across 10 strict architectural layers, `0` errors, `0` warnings.
- **Formatting and conventions (`npm run format:check`, `npm run check:conventions`):** `purs-tidy`, `prettier`, 1-to-1 `.js`/`.rs` host FFI parity, zero forbidden imports, zero em-dashes.
- **Documentation and assets (`npm run check:docs`, `npm run check:source-map`, `npm run check:charts`, `npm run check:version-sync`):** `0` broken links, `0` missing anchors, `0` orphan docs, 9 Neon DSO SVG charts synchronized with `?v=<sha8>` hashes.
- **Shell and Python quality (`npm run check:shell`, `npm run check:python`):** `shellcheck` clean on `install.sh` and helper scripts; `ruff check` and `py_compile` clean across runtime, FFI, and examples.

## Correctness suites

| Suite | Scope | Modes & runtimes | Result |
| --- | --- | --- | --- |
| Golden tests (`npm run test:golden`) | Generated Python snapshots | Release modular + bundle | **PASS** |
| Codegen & multi-type tests (`npm run test:codegen`) | 14 test suites incl. `optimizations-multitype.mjs` (`Int`, `Number` IEEE-754, `String` UTF-16, `Boolean`, `Record`, ADT, `newtype`, TCO), `daemon.mjs` (byte-exact parity, invalidation, LRU cap, idle shutdown, JS fallback), and JS == Native parity | Release, `--bundle`, `--dev`, `--daemon` | **PASS** |
| Upstream passing fixtures (`tools/test/run-passing.mjs`) | **322 / 322** active PureScript compiler fixtures | Release modular, `--bundle-only`, `--dev` on Python 3.12 & 3.13 | **322 / 322 PASS** |
| Sibling library ports (`tools/test/run-library-tests.mjs`) | **58 / 58** `pypurs-*` libraries (incl. `pypurs-aff` on `asyncio`, `pypurs-node-http`, `pypurs-spec`) | Modular + `--bundle-only` on Python 3.12 & 3.13 + `pytest` | **58 / 58 PASS** |
| Runnable examples & smoke (`npm run test:smoke`) | `hello-world`, `hello-ffi`, `uv-packages-ffi`, `ai-ml-numpy-torch`, `task-list-api` (HTTP + SQLite + `SIGTERM`), `install.sh --from-file` | Modular, `--bundle-only`, `--dev` | **PASS** |
| Self-compile corpus (`tools/test/self-compile-corpus.mjs`) | 1,228 generated `.py` modules | Release + `--dev`, `py_compile` + `ruff check` | **PASS** |
| Production corpus (`b8x`) | 2,711 workspace modules (1,287 reachable from `Test.Main`) | Release + `--dev`, JS == Native byte-for-byte identity (1,290 `.py` files) | **PASS** |
| `polypurs` benchmark suite | **153 / 153** pure + **153 / 153** FP FFI + **153 / 153** imp. FFI (151 Stable + 2 WIP, incl. `ArrayIndexing`, `JsonDecoding`, `JsonTypedAst`) + 4 Extended | 3 validated processes on CPython 3.13 (M4 Pro) | **100% exact oracles** |
