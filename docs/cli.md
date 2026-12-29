# CLI reference

```text
Usage: pypurs [options]
```

## Subcommands

| Command | Description |
| --- | --- |
| `pypurs init <dir>` | Scaffold a runnable zero-dependency PureScript + Python 3.12+ project in `<dir>`. |
| `pypurs daemon start\|stop\|status` | Start, stop, or inspect the opt-in persistent Unix-socket build daemon (`--socket <path>` optional). |
| `pypurs --version` | Print the `pypurs` version string. |
| `pypurs --help` | Print CLI usage and options. |

## Build daemon (`pypurs daemon`)

```bash
pypurs daemon start [--socket <path>]   # Start the persistent build daemon in the background
pypurs daemon status [--socket <path>]  # Print PID, uptime, request count, cached workspaces (exits 1 if stopped)
pypurs daemon stop [--socket <path>]    # Stop the daemon and unlink its Unix socket
```

The build daemon is **strictly opt-in** (zero background processes are started unless `--daemon`, `PYPURS_DAEMON=1`, or `pypurs daemon start` is used). It keeps the resolved Spago workspace, `mu` interfaces, binary cache index, and module stubs warm in RAM while keeping strict byte-for-byte parity with cold CLI builds.

- Auto-starts detached on the first `pypurs --daemon ...` (or `PYPURS_DAEMON=1` outside CI) invocation.
- Uses a private (`0600`) per-binary Unix socket (`/tmp/pypurs-daemon-<uid>-<hash>.sock`; override with `--socket` or `PYPURS_DAEMON_SOCKET`).
- Caps cached workspaces at 4 (LRU), exits automatically and removes its socket after 30 minutes of inactivity (`PYPURS_DAEMON_IDLE_SECS`, `0` to disable) or on `SIGINT`/`SIGTERM`, and falls back transparently to a local in-process build when Unix sockets are unavailable (Windows or the Node.js host).

## Build modes and entrypoints

| Flag | Description |
| --- | --- |
| `--main <Module>` | Root entry module (for example `Main` or `Test.Main`). Emits `output/<Module>/main.py` and dead-code-eliminates unreachable modules. |
| `--dev` | Fast development profile: skips heavy optimization passes for rapid cold and incremental rebuilds. |
| `--release` | Release optimization profile (default): runs PBO TAST optimizations and all `PyPass` Python AST optimizations. |
| `--bundle` | Emit both modular Python (`output/_ps/*.py` + `main.py`) and a single self-contained file (`output/<Module>/main.bundle.py`). |
| `--bundle-only` | Emit only the single self-contained Python bundle (`output/<Module>/main.bundle.py`). |
| `--watch` | Watch source files and recompile incrementally on change. |
| `--daemon` | Run the build through the persistent Unix-socket daemon (auto-starts on first call, falls back locally if unavailable). Mutually exclusive with `--no-daemon` and `--watch`. |
| `--no-daemon` | Force a local in-process build even when `PYPURS_DAEMON=1` is set. |
| `--socket <path>` | Override the Unix socket path used by `--daemon` and `pypurs daemon` subcommands. |

## Input and workspace options

| Flag | Description |
| --- | --- |
| `--spago` | Discover workspace sources via `spago.yaml` / `spago.lock` and `.spago/` (default when `spago.yaml` is present). |
| `--spago-test` | Include `package.test` sources and dependencies from `spago.yaml`. |
| `--from-corefn` | Read pre-compiled typed CoreFn JSON from `--output` instead of running the embedded `mu` frontend. |
| `--output <dir>` | Output directory for generated Python files and `.pypurs-cache` (default: `output`). |
| `--no-cache` | Bypass the modular binary cache v4 and recompile all reachable modules from scratch. |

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
| `PYPURS_DAEMON=1` | Opt into the persistent build daemon for normal cached builds (ignored when `CI=true`, `--no-daemon`, or `--watch` is passed). |
| `PYPURS_DAEMON_SOCKET` | Override the default per-binary Unix socket path (`/tmp/pypurs-daemon-<uid>-<hash>.sock`). |
| `PYPURS_DAEMON_IDLE_SECS` | Inactivity auto-shutdown timeout in seconds for the persistent daemon (default `1800` = 30 min; `0` disables auto-shutdown). |
| `PYPURS_JS=1` | When running through the wrapper script `bin/pypurs`, force the Node.js host (`bin/pypurs.js`) instead of `bin/pypurs-native`. |
| `PYPURS_PYTHON` | Override the Python 3.12+ interpreter used by test and benchmark runners. |
