<p align="center">
  <img src="assets/pypurs-logo-badge.png" alt="pypurs logo" height="80" />
</p>

<h1 align="center">🐍<br>pypurs</h1>

<p align="center">
  Compile PureScript to <strong>typed Python 3.12+</strong> and <strong>zero-dependency stdlib apps</strong>.
</p>

<p align="center">
  <strong>Faster than hand-written FP Python</strong>, with <strong><code>asyncio</code> behind <code>Aff</code></strong>, from a <strong>single binary</strong>.
</p>

<p align="center">
  Written in PureScript · Compiled to a native binary by <a href="https://github.com/0x000000000000000000001/purust"><code>purust</code></a>
</p>

<p align="center">
  <strong>Zero Node.js · Zero <a href="https://github.com/purescript/purescript"><code>purs</code></a> · Just Python 3.12+</strong>
</p>

---

`pypurs` is an **autonomous native binary** (compiled to Rust by [purust](https://github.com/0x000000000000000000001/purust)) embedding the [mu](https://github.com/0x000000000000000000001/mu) micro-compiler,
[`purescript-backend-optimizer`](https://github.com/aristanetworks/purescript-backend-optimizer), and typed Python 3.12+ codegen.
It emits clean **Python 3.12+** modules (or a single self-contained bundle), requires zero PyPI dependencies for pure PureScript apps (including `Aff` on `asyncio`, `UUID`, `JSON`, `BigInt`, and HTTP + SQLite), and integrates directly with `uv`, `pyproject.toml`, NumPy, PyTorch, and Polars.
Targets **Linux amd64**, **Linux arm64**, and **macOS arm64**.

> Runtime and compile-time performance are under continuous improvement. If your codebase hits a corner case or an unexpected slowdown, please [open an issue](https://github.com/0x000000000000000000001/pypurs/issues) with a minimal repro. Quick-and-dirty issues or repros written by AI are welcome: what matters most is getting feedback to keep improving the compiler.

![pypurs single-binary pipeline: PureScript source through pypurs into typed Python 3.12+ modules or bundle, with zero Node.js and zero purs](docs/assets/pypurs-funnel.png)

## Try it and delete it (no global install)

Install in a temporary folder without touching `~/.local/bin` or your `PATH`:

```bash
mkdir -p /tmp/pypurs-try && cd /tmp/pypurs-try
curl -fsSL https://raw.githubusercontent.com/0x000000000000000000001/pypurs/main/install.sh | PYPURS_INSTALL_DIR="$PWD" sh
./pypurs init hello && cd hello
```

Compile:

```bash
../pypurs --main Main
```

Run:

```bash
python3 output/Main/main.py
```

Clean up everything afterwards:

```bash
cd ~ && rm -rf /tmp/pypurs-try
```

## Quick start

Install `pypurs` globally:

```bash
curl -fsSL https://raw.githubusercontent.com/0x000000000000000000001/pypurs/main/install.sh | sh
```

Start a new project:

```bash
pypurs init hello && cd hello
pypurs --main Main && python3 output/Main/main.py
```

Or in an existing [Spago](https://github.com/purescript/spago) project:

```bash
spago fetch                                                         # Once, to populate .spago/ and spago.lock
pypurs --main Main && python3 output/Main/main.py                   # Release build (default)
pypurs --daemon --dev --main Main                                   # Opt-in persistent daemon (4-5 ms no-op, 36-43 ms 1-file)
pypurs --dev --watch --main Main                                    # Fast incremental watch loop
pypurs --main Main --bundle-only && python3 output/Main/main.bundle.py  # Single-file bundle
```

Keep your existing PureScript IDE/LSP setup (see [Editor and LSP](#editor-and-lsp)).

<details>
<summary>Pin a version, download manually, or use Nix / npm / uv / --from-corefn</summary>

<!-- pypurs:install:start -->
Pin a specific version (`1.1.0`; `install.sh` verifies SHA-256 automatically):

```bash
# Installer script
curl -fsSL https://raw.githubusercontent.com/0x000000000000000000001/pypurs/main/install.sh | PYPURS_VERSION=1.1.0 sh

# Optional npm package (JS host on Node.js 20+, for Spago/npm workspaces)
npm install --save-dev --save-exact --ignore-scripts pypurs@1.1.0

# Nix flake (see docs/nix.md)
nix run github:0x000000000000000000001/pypurs/v1.1.0 -- --version

# Run inside a uv / pyproject.toml virtual environment (for NumPy, PyTorch, httpx, ...)
uv run python output/Main/main.py

# Optional: compile from pre-generated typed CoreFn JSON instead of embedded mu
pypurs --from-corefn --output output --main Main

# Source checkout
git clone https://github.com/0x000000000000000000001/pypurs.git && cd pypurs && git checkout v1.1.0
```

- **Manual binary:** download `pypurs-1.1.0-<target>` and its `-SHA256SUMS` from [release `v1.1.0`](https://github.com/0x000000000000000000001/pypurs/releases/tag/v1.1.0) (or [all releases](https://github.com/0x000000000000000000001/pypurs/releases)), verify, `chmod +x`, and place on `PATH` as `pypurs`.
<!-- pypurs:install:end -->

- **PyPI dependencies:** pure PureScript apps (including `Aff`, `UUID`, `JSON`, and `node-http` / `sqlite3`) require zero PyPI packages. When calling Python ecosystems like `numpy`, `torch`, `polars`, or `httpx`, manage them in a standard `pyproject.toml` with `uv` or `pip`.
- **Adding PureScript libraries (`prelude`, `effect`, `console`, `aff`, ...):** see the [Libraries guide](docs/libraries.md) and [Quickstart](docs/quickstart.md#3-add-purescript-libraries-pypurs--ports).
- **Nix guide:** see [docs/nix.md](docs/nix.md) for development shells and `nix build`.

<!-- pypurs:source-version:start -->
For installation, start with the [latest published release](https://github.com/0x000000000000000000001/pypurs/releases/latest)
and the guides at its tag. This guide targets the version in this checkout:
`pypurs@1.1.0`.
<!-- pypurs:source-version:end -->

</details>

## Performance

Lower is better. Measured on Apple M4 Pro (macOS arm64, CPython 3.13.18, Node 24 / V8). Full results in [polypurs](https://github.com/0x000000000000000000001/polypurs) · [Quality record](docs/quality.md).

### Runtime

**3.18x faster** than hand-written FP-style Python FFI (`1504.66 ms` vs `4786.13 ms` across all 151 Stable benchmarks), and within `1.14x` of hand-written imperative Python FFI (`1318.83 ms`), while beating imperative Python FFI across the 150 in-process benchmarks (`808.68 ms` vs `896.93 ms`).

![Runtime comparison on CPython 3.13: Python FFI (imp.), pypurs, and Python FFI (FP) across 151 Stable tests (lower is better)](docs/assets/bench-runtime.svg?v=9fc857a4)

![Runtime comparison ratio vs C (-O3) on CPython 3.13: Python FFI (imp.), pypurs, and Python FFI (FP) (lower is better)](docs/assets/bench-runtime-ratio-c.svg?v=b1e25389)

![Runtime comparison ratio vs purs JS on CPython 3.13: Python FFI (imp.), pypurs, and Python FFI (FP) (lower is better)](docs/assets/bench-runtime-ratio-js.svg?v=4d5b7cd0)

<sub>Source table: [153 Python benchmarks](https://github.com/0x000000000000000000001/polypurs#python)<br>Related table: [Extended (I/O, mutability, async)](https://github.com/0x000000000000000000001/polypurs#extended-results) (`Aff Operations` at `0.99x` /JS, `STArray Operations` at `0.45x` /JS)</sub>

### Compilation

**14.31x faster** in `--dev` (`3.37 s`) and **5.94x faster** in Release (`8.12 s`) than `purs → JS` (`48.21 s`) on [`b8x`](https://github.com/0x000000000000000000001/b8x.pub) (2,711 workspace modules, 1,287 reachable from `Test.Main`, cold + 3 single-file incremental edits), faster in Release than [Iris](https://github.com/purefunctor/purescript-iris) (`9.79 s`).

![End-to-end b8x compilation: PS to IR (mu), Python (pypurs), and JS (iris, purs) across 2,711 modules (lower is better)](docs/assets/bench-b8x.svg?v=a2ff053d)

![End-to-end b8x compilation ratio vs purs JS: PS to IR (mu), Python (pypurs), and JS (iris, purs) (lower is better)](docs/assets/bench-b8x-ratio-js.svg?v=edf70e76)

**Incremental rebuilds (combined total of 3 single-file edit scenarios: entry literal, entry structural export, and shared utility):** `0.39 s` in `--dev` (**57x faster** than `purs`, **18x faster** than [Iris](https://github.com/purefunctor/purescript-iris)) and `3.95 s` in Release.

![Incremental b8x compilation (combined total of 3 single-file edits across 2,711 modules): PS to IR (mu), Python (pypurs), and JS (iris, purs) (lower is better)](docs/assets/bench-b8x-inc.svg?v=d1e9ef6f)

![Incremental b8x compilation ratio vs purs JS (combined total of 3 single-file edits across 2,711 modules): PS to IR (mu), Python (pypurs), and JS (iris, purs) (lower is better)](docs/assets/bench-b8x-inc-ratio-js.svg?v=a40f3291)

<sub>Source table: [`b8x` JS vs Go vs PHP vs Rust vs Python vs Multi-tier (`octopurs`)](https://github.com/0x000000000000000000001/polypurs#focus-on-b8x-js-vs-go-vs-php-vs-rust-vs-python-vs-multi-tier-octopurs-end-to-end-compilation-2711-modules-testmain)<br>Related table: [10 projects cold (JS host vs Rust native)](https://github.com/0x000000000000000000001/polypurs#-to-python)</sub>

### Persistent build daemon (`--daemon`, opt-in)

For instant inner loops (editor save hooks, test runners, and repeated CLI calls), `pypurs` includes a strictly opt-in persistent Unix-socket build daemon. It keeps the resolved Spago workspace, `WarmMuCache` interfaces, binary `CacheIndex`, and module stubs warm in RAM (capped at 4 workspaces LRU, auto-exiting after 30 minutes of inactivity via `PYPURS_DAEMON_IDLE_SECS`), with **byte-for-byte identical output** to cold CLI builds and transparent local fallback when Unix sockets are unavailable:

```bash
pypurs --daemon --dev --main Main       # Auto-starts the daemon on first call
export PYPURS_DAEMON=1                  # Opt in automatically (ignored when CI=true or --no-daemon)
pypurs daemon status                    # Inspect PID, uptime, requests, and cached workspaces
pypurs daemon stop                      # Stop the daemon and remove its socket
```

Measured on Apple M4 Pro (`pypurs-native`, median of 7 no-op / 5 single-file edit runs, warm-disk CLI vs `--daemon`):

| Project | Mode | No-op (CLI -> `--daemon`) | 1-file literal edit | 1-file structural edit |
| --- | --- | --- | --- | --- |
| `examples/task-list-api` (162 modules) | `--dev` | `27.7 ms` -> **`4.9 ms`** (`5.6x`) | `49.6 ms` -> **`38.6 ms`** | `47.1 ms` -> **`36.3 ms`** |
| `examples/task-list-api` (162 modules) | `--release` | `23.9 ms` -> **`3.7 ms`** (`6.4x`) | `52.3 ms` -> **`42.6 ms`** | `52.8 ms` -> **`43.0 ms`** |
| [`b8x`](https://github.com/0x000000000000000000001/b8x.pub) (2,711 workspace / 1,287 reachable) | `--dev` | `81.7 ms` -> **`5.5 ms`** (`14.8x`) | `127.4 ms` -> **`101.4 ms`** | `127.2 ms` -> **`100.5 ms`** |
| [`b8x`](https://github.com/0x000000000000000000001/b8x.pub) (2,711 workspace / 1,287 reachable) | `--release` | `84.3 ms` -> **`5.6 ms`** (`14.9x`) | `146.3 ms` -> **`130.2 ms`** | `147.0 ms` -> **`128.6 ms`** |

See [CLI reference](docs/cli.md) for `--socket`, `--no-daemon`, and daemon environment variables.

## Using PureScript libraries (`pypurs-*`)

- **Pure PureScript libraries** (no JavaScript FFI) work directly from the PureScript Registry with no override.
- **Libraries with JavaScript FFI** (`prelude`, `effect`, `console`, `arrays`, `strings`, `aff`, `argonaut-core`, `simple-json`, `node-*`, ...) use their official `pypurs-*` Python port under `workspace.extraPackages` in `spago.yaml`, then `spago fetch` once (or local `path:` checkouts with zero Spago).
- All 58 core ports require **zero PyPI packages** (Python 3.12+ stdlib only), and `--main` validates every reachable Python FFI binding upfront. See the **[Libraries guide](docs/libraries.md)** for the complete pinned catalog and copy-pasteable `extraPackages` snippet.

## Why pypurs?

Python dominates AI, machine learning, data engineering, scientific computing, and automation, yet large Python codebases still suffer from dynamic runtime surprises, fragile refactors, and ad-hoc state management. `pypurs` brings PureScript's algebraic types and sound inference directly onto Python 3.12+ with zero friction:

- **Direct access to Python's AI/ML & native ecosystem**: keep business rules, pipelines, and ADTs in sound PureScript while calling NumPy, PyTorch, Polars, or CUDA kernels zero-copy through `memoryview` and thin `.py` FFI (releasing the GIL inside native kernels).
- **Clean, optimized Python 3.12+ codegen**: tuple ADT ABI with zero class overhead, full typed TAST optimization passes, closed-region scalar lowering, guarded Int32 range arithmetic, direct `while True:` TCO loops, `Maybe` deforestation, copy-once in-place TCO record updates, and `ruff`-clean output that beats hand-written FP Python by `3.18x` across 151 Stable benchmarks.
- **Native `asyncio` behind `Aff`**: `Effect.Aff` maps directly onto Python's standard library `asyncio` event loop with cooperative fiber cancellation (`asyncio.CancelledError`) and graceful `SIGTERM` shutdown, with zero PyPI dependencies.
- **Fast incremental compilation and flexible deploys**: parallel modular codegen, binary cache v4 with early cutoff, targeted `.pyc` invalidation, `--dev --watch` rebuilds in `~0.12 s` on 2,711 modules, and modular or single-file `--bundle-only` output.
- **Ergonomic, idiomatic Python 3.12+ FFI**: bind ordinary `def`, `async def`, PEP 695 generic functions, and `@pypurs_export` directly, with no `$exports` or callback boilerplate.
- **Zero Node.js, zero npm, zero `purs`**: just `pypurs` and Python `3.12+`.
- **Production-ready (`v1.1.0`)**: validated across 322/322 upstream PureScript passing fixtures, multi-type optimization tests, 58/58 `pypurs-*` library suites, a runnable HTTP + SQLite API, a 1,228-module self-compile corpus, and the 2,711-module `b8x` workspace with JS == Native byte-for-byte output identity ([Quality record](docs/quality.md) · [Publication scope](docs/publication-scope.md)).

## Idiomatic Python FFI

Implement a PureScript `foreign import` with ordinary Python 3.12+ functions in a `.py` file right beside your `.purs` module, with `from __future__ import annotations`, PEP 695 generics, `async def` coroutines, and **zero `$exports` or callback boilerplate**:

```purescript
-- src/Greet.purs
import Effect (Effect)
import Effect.Aff (Aff)
import Effect.Aff.Compat (EffectFnAff, fromEffectFnAff)

foreign import greet :: String -> String
foreign import firstOr :: forall a. a -> Array a -> a
foreign import logLine :: String -> Effect Unit
foreign import fetchBodyImpl :: String -> EffectFnAff { body :: String, status :: Int }

fetchBody :: String -> Aff { body :: String, status :: Int }
fetchBody url = fromEffectFnAff (fetchBodyImpl url)
```

```python
# src/Greet.py
from __future__ import annotations

import asyncio
import urllib.request


def greet(name: str) -> str:
    return f"Hello from {name}"


def firstOr[T](fallback: T, xs: list[T]) -> T:
    return fallback if not xs else xs[0]


def logLine(msg: str) -> None:
    print(msg)  # auto-wrapped as a lazy Effect


async def fetchBodyImpl(url: str) -> dict[str, object]:
    # Runs on asyncio; Exception rejects Aff; Aff cancellation raises CancelledError.
    def _fetch() -> tuple[str, int]:
        with urllib.request.urlopen(url, timeout=10) as resp:
            return resp.read().decode("utf-8"), resp.status

    body, status = await asyncio.to_thread(_fetch)
    return {"body": body, "status": status}
```

Compare with the JavaScript FFI equivalent for the **exact same `src/Greet.purs`**:

```js
// src/Greet.js
export const greet = name => "Hello from " + name;

export const firstOr = fallback => xs => xs.length === 0 ? fallback : xs[0];

export const logLine = msg => () => { console.log(msg); };

export const fetchBodyImpl = url => (onError, onSuccess) => {
    const ac = new AbortController();
    fetch(url, { signal: ac.signal })
        .then(async res => ({ body: await res.text(), status: res.status }))
        .then(onSuccess, onError);
    return (_err, _onCancelErr, onCancelOk) => { ac.abort(); onCancelOk(); };
};
```

**How `pypurs` bridges the types automatically:**

- **Pure functions** stay unboxed and direct, with no manual currying lambdas.
- **`Effect`** runs lazily with no `lambda: ...` thunk boilerplate.
- **`EffectFnAff`** (lifted into `Aff` via `fromEffectFnAff`) runs native `async def` coroutines on **`asyncio`**, maps Python exceptions to `Aff` errors, and forwards `Aff` fiber cancellation directly to `asyncio.Task.cancel()`.
- **Reserved Python keywords** (`from`, `class`, `in`, `lambda`, ...) export cleanly with `@pypurs_export("...")`.

**Built for multi-backend PureScript.** Because `Effect` and `EffectFnAff` are standard PureScript contracts, each backend maps them to its own native async and cancellation model: `() =>` thunks, callbacks, and `AbortController` in JS, versus native `async def` and `asyncio` task cancellation in Python.

**Using PyPI packages (`uv` / `pip`):** pure PureScript apps (including `Aff`, `UUID`, `JSON`, and `node-http`) require zero PyPI packages. To call external Python libraries such as `numpy`, `torch`, `polars`, `httpx`, or `pydantic`, declare them in `pyproject.toml`, install with `uv sync` (or `pip install`), compile with `pypurs --main Main`, and run with `uv run python output/Main/main.py`.

Your `.py` and `.js` files can live side by side next to the exact same `.purs` module, and your `.py` file remains standard Python 3.12+ you can lint (`ruff check`), type-check (`mypy` / `pyright`), and unit-test directly with `pytest`. See the [Idiomatic Python FFI guide](docs/ffi-idiomatic.md), [Hello FFI](examples/hello-ffi/README.md), [uv Packages FFI](examples/uv-packages-ffi/README.md), and [AI/ML NumPy & PyTorch](examples/ai-ml-numpy-torch/README.md).

## Guides

| I want to… | Read |
| --- | --- |
| Build my first app (zero-dep, libraries, `uv` / PyPI) | [Quickstart](docs/quickstart.md) |
| Use PureScript libraries (`pypurs-*` ports & `extraPackages`) | [Libraries guide](docs/libraries.md) |
| Migrate an existing JS PureScript project | [Migration guide](docs/migration.md#from-a-purescript-javascript-project) |
| Call Python / AI / ML libraries from PureScript | [Python FFI guide](docs/ffi-idiomatic.md) · [Runtime ABI](docs/ffi-contract.md) |
| Browse runnable examples | [Hello World](examples/hello-world/README.md) · [Hello FFI](examples/hello-ffi/README.md) · [uv Packages](examples/uv-packages-ffi/README.md) · [AI/ML NumPy & PyTorch](examples/ai-ml-numpy-torch/README.md) · [Task list API](examples/task-list-api/README.md) ([all](examples/README.md)) |
| Deploy to production Python | [Deployment models](docs/deployment.md) (`--bundle-only`, modular, Docker + `uv`, `asyncio`) |
| Look up CLI flags, `--watch`, `--bundle`, or Nix | [CLI reference](docs/cli.md) · [Nix guide](docs/nix.md) |
| Check limitations or diagnose an error | [Limitations](docs/limitations.md) · [Troubleshooting](docs/troubleshooting.md) |
| Understand quality, releases, or compiler internals | [Quality record](docs/quality.md) · [Architecture](docs/architecture.md) · [All docs](docs/index.md) |

## Editor and LSP

`pypurs` does not replace your editor's LSP. Keep using [`purescript-language-server`](https://github.com/nwolverson/purescript-language-server) (`purs ide`) or `purescript-analyzer` (`iris`) in VS Code, Cursor, Neovim, Emacs, Helix, or Zed.

- **Python-only FFI projects (no `.js` files):** set `"purescript.codegenTargets": ["corefn"]` in your editor's LSP settings (for example `.vscode/settings.json`). This stops `purs ide` from requiring `.js` FFI modules; `pypurs` ignores upstream non-TAST `corefn.json` files automatically so both tools coexist cleanly in `output/` (or pass `--output <dir>` to isolate generated Python and caches).
- **Build loop while editing:** run `pypurs --dev --watch --main Main` in a terminal, or wire `pypurs --daemon` directly as your LSP build command (`pypurs` emits `purs`-compatible `--json-errors` diagnostics):

```json
{
  "purescript.codegenTargets": ["corefn"],
  "purescript.buildCommand": "pypurs --daemon --dev --json-errors --main Main"
}
```

## Development

```bash
git clone https://github.com/0x000000000000000000001/pypurs.git && cd pypurs
# git checkout <tag-or-commit>  # Optional: pin a specific version
npm ci && npm run build         # JS compiler host (bin/pypurs.js)
npm run build:native            # Autonomous native binary (via purust + Rust)
npm run check                   # Format, conventions, docs, charts, shell, Python, goldens, and codegen tests
```

Contributions are very welcome (**AI-assisted contributions accepted**). See [development](docs/development.md), [contributing](CONTRIBUTING.md), [tools](tools/README.md), [libraries](docs/libraries.md), and [source manifest](bootstrap-sources.json).

## Credits and license

Built on [mu](https://github.com/0x000000000000000000001/mu) and [Arista's purescript-backend-optimizer](https://github.com/aristanetworks/purescript-backend-optimizer), inspired by [purescript-native](https://github.com/andyarvanitis/purescript-native), [gopurs](https://github.com/0x000000000000000000001/gopurs), [phpurs](https://github.com/0x000000000000000000001/phpurs), and [purust](https://github.com/0x000000000000000000001/purust).

[MIT license](LICENSE) · [NOTICE](NOTICE) · [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) · [SECURITY.md](SECURITY.md) · [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md)
