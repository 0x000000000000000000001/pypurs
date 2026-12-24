# CLI reference

```text
Usage: pypurs [options]
```

## Subcommands

| Command | Description |
| --- | --- |
| `pypurs init <dir>` | Scaffold a runnable zero-dependency PureScript + Python 3.12+ project in `<dir>`. |
| `pypurs --version` | Print the `pypurs` version string. |
| `pypurs --help` | Print CLI usage and options. |

## Build modes and entrypoints

| Flag | Description |
| --- | --- |
| `--main <Module>` | Root entry module (for example `Main` or `Test.Main`). Emits `output/<Module>/main.py` and dead-code-eliminates unreachable modules. |
| `--dev` | Fast development profile: skips heavy optimization passes for rapid cold and incremental rebuilds. |
| `--release` | Release optimization profile (default): runs PBO TAST optimizations and all `PyPass` Python AST optimizations. |
| `--bundle` | Emit both modular Python (`output/_ps/*.py` + `main.py`) and a single self-contained file (`output/<Module>/main.bundle.py`). |
| `--bundle-only` | Emit only the single self-contained Python bundle (`output/<Module>/main.bundle.py`). |
| `--watch` | Watch source files and recompile incrementally on change. |

## Input and workspace options

| Flag | Description |
| --- | --- |
| `--spago` | Discover workspace sources via `spago.yaml` / `spago.lock` and `.spago/` (default when `spago.yaml` is present). |
| `--spago-test` | Include `package.test` sources and dependencies from `spago.yaml`. |
| `--from-corefn` | Read pre-compiled typed CoreFn JSON from `--output` instead of running the embedded `mu` frontend. |
| `--output <dir>` | Output directory for generated Python files and `.pypurs-cache` (default: `output`). |
| `--no-cache` | Bypass the modular binary cache v3 and recompile all reachable modules from scratch. |

## Diagnostics and profiling

| Flag | Description |
| --- | --- |
| `--strict` | Treat compiler and FFI warnings as errors. |
| `--json-errors` | Emit `purs`-compatible JSON diagnostics for editor / LSP integration. |
| `--profile-build` | Print a machine-readable JSON build profile with per-phase and per-module timings. |
| `--verbose` | Print phase timings (`mu frontend`, `optimize + emit`, `backend total`) and cache hit/miss counts. |

## Environment variables

| Variable | Effect |
| --- | --- |
| `PYPURS_JS=1` | When running through the wrapper script `bin/pypurs`, force the Node.js host (`bin/pypurs.js`) instead of `bin/pypurs-native`. |
| `PYPURS_PYTHON` | Override the Python 3.12+ interpreter used by test and benchmark runners. |
