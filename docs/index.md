# pypurs documentation

Welcome to the `pypurs` documentation. `pypurs` is an autonomous PureScript compiler backend targeting typed Python 3.12+ (`from __future__ import annotations`, PEP 695 generics, `asyncio`-backed `Aff`, zero PyPI dependencies for pure apps).

## Getting started

- [Quickstart](quickstart.md): install `pypurs`, scaffold a project, compile, run, and wire up `pypurs-*` libraries or `uv` / `pyproject.toml`.
- [Libraries guide](libraries.md): complete catalog of all 58 pinned `pypurs-*` core library ports with a copy-pasteable `workspace.extraPackages` snippet.
- [CLI reference](cli.md): flags, build profiles (`--release`, `--dev`), `--bundle-only`, `--watch`, `--from-corefn`, `--json-errors`, and `--profile-build`.
- [Migration guide](migration.md): migrate an existing PureScript JavaScript project to `pypurs`.

## Python FFI & runtime

- [Idiomatic Python FFI](ffi-idiomatic.md): write ordinary Python 3.12+ functions, `async def` coroutines, `@pypurs_export` bindings, `memoryview` / NumPy / PyTorch zero-copy hooks, and unit tests with `pytest`.
- [Runtime ABI & FFI contract](ffi-contract.md): versioned Python runtime ABI, tuple ADT layout, `Int` 32-bit semantics, `Effect` and `EffectFnAff` conventions, and `_rt` primitives.
- [Host FFI boundaries](ffi-boundaries.md): JS and Rust host FFI parity for compiling `pypurs` itself.

## Deployment & operations

- [Deployment models](deployment.md): modular packages, single-file `--bundle-only` scripts, Docker slim images, `uv` environments, `asyncio` services, and graceful `SIGTERM` handling.
- [Nix guide](nix.md): `flake.nix`, `shell.nix`, reproducible builds, and development shells.
- [Limitations](limitations.md): known trade-offs (`Int` 32-bit wrap semantics, UTF-16 vs Unicode code points, CPython GIL vs C/CUDA native extensions, PyPy notes).
- [Troubleshooting](troubleshooting.md): diagnosing FFI mismatches, missing `pypurs-*` overrides, `.pyc` caching, and recursion depth.

## Compiler internals & quality

- [Architecture overview](architecture.md): end-to-end architecture from embedded `mu` to PBO TAST to `PyAst` passes and Python printing.
- [Compiler deep dive](compiler.md):
  - [Pipeline](compiler/pipeline.md)
  - [Optimization passes](compiler/passes.md)
  - [TAST lowering](compiler/lowering.md)
  - [Python printing & runtime](compiler/printing.md)
  - [File emission & `.pyc` invalidation](compiler/emission.md)
  - [Diagnostics](compiler/diagnostics.md)
  - [Source map](compiler/source-map.md) (auto-generated from module headers)
- [Modular binary cache v3](cache.md): content-addressed caching, stub cache, and early cutoff.
- [Build profiling](build-profile.md): `--profile-build` JSON schema and phase timings.
- [Benchmark protocol](benchmark-protocol.md): official `polypurs` M4 Pro methodology and CI guardrails.
- [Quality record](quality.md): verification record for `v1.0.0`.
- [Development guide](development.md): building JS and native hosts, formatting, conventions, and contributing.
- [Testing guide](testing.md): golden tests, codegen multi-type tests, 322 passing fixtures, 58 library suites, and self-compilation corpus.
- [Release process](release.md): Tier-1 native builds, Sigstore provenance, draft releases, and OIDC npm publishing.
- [Publication scope](publication-scope.md): package identity, versioning, and supported platforms.
- [Architecture Decision Records](decisions/README.md): recorded design decisions (`ADR-0001` through `ADR-0005`).
