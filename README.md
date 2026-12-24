<p align="center">
  <img src="assets/pypurs-logo-badge.png" alt="pypurs logo" height="80" />
</p>

<h1 align="center">🐍<br>pypurs (WIP)</h1>

<p align="center">
  Compile PureScript to <strong>typed Python 3.12+</strong> for <strong>AI/ML, scientific computing, and backend apps</strong>.
</p>

<p align="center">
  <strong>Super-optimized Python codegen</strong>, seamless <strong>C/C++/CUDA native extensions</strong>, from a <strong>single binary</strong>.
</p>

<p align="center">
  Written in PureScript · Compiled to a native binary by <a href="https://github.com/0x000000000000000000001/purust"><code>purust</code></a>
</p>

<p align="center">
  <strong>Zero Node.js · Zero <a href="https://github.com/purescript/purescript"><code>purs</code></a> · Just Python 3.12+</strong>
</p>

---

> [!NOTE]
> **Work in progress (WIP).** `pypurs` is currently in its early design and implementation phase. Prebuilt binaries, `pypurs-*` library ports, and benchmark results are not published yet; the sections below outline the planned CLI, FFI contract, and ecosystem integration (following the same architecture as [`gopurs`](https://github.com/0x000000000000000000001/gopurs), [`purust`](https://github.com/0x000000000000000000001/purust), [`phpurs`](https://github.com/0x000000000000000000001/phpurs), and [`purjs`](https://github.com/0x000000000000000000001/purjs)).

`pypurs` is an **autonomous native binary** (written in PureScript and compiled to Rust by [purust](https://github.com/0x000000000000000000001/purust)) embedding the [mu](https://github.com/0x000000000000000000001/mu) micro-compiler,
[`purescript-backend-optimizer`](https://github.com/aristanetworks/purescript-backend-optimizer) (TAST fork), and typed Python 3 codegen.
It emits clean, type-annotated **Python 3.12+** modules (or a single self-contained script), works with zero PyPI packages for pure PureScript apps (including `Aff` on Python's built-in `asyncio`), and integrates directly with `uv` / `pip` (`pyproject.toml`) and native C/C++/CUDA extensions (PyTorch, NumPy, SciPy, JAX, Polars, FastAPI, ...).
Planned targets: **Linux amd64**, **Linux arm64**, and **macOS arm64**.

> Runtime and compile-time performance are core design priorities. If you have feedback, early use cases, or AI/ML integration ideas, please [open an issue](https://github.com/0x000000000000000000001/pypurs/issues). Quick-and-dirty issues or repros written by AI are welcome: what matters most is getting feedback to shape the compiler.

## Try it and delete it (no global install)

*Planned UX (prebuilt binaries and `install.sh` are coming soon).*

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

*Planned workflow (coming soon).*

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
spago fetch                                                        # Once, to populate .spago/ and spago.lock
pypurs --main Main && python3 output/Main/main.py                  # Release build (default, modular Python packages)
pypurs --dev --watch --main Main                                   # Fast incremental dev loop
pypurs --main Main --bundle-only && python3 output/Main/main.bundle.py  # Single-file self-contained script
```

Keep your existing PureScript IDE/LSP setup (see [Editor and LSP](#editor-and-lsp)).

<details>
<summary>Planned options: version pinning, Nix, virtualenvs (uv / pip), and source builds</summary>

- **Version pinning & SHA-256 verification:** `install.sh` will support `PYPURS_VERSION=<version>` with automatic SHA-256 verification, alongside manual GitHub Release binaries (`pypurs-<version>-<target>`), a Nix flake, and an optional npm JS host package.
- **Python dependencies (`uv` / `pip` / `pyproject.toml`):** pure PureScript apps (including `Aff` and `UUID`) will require zero PyPI packages. When calling third-party Python packages or C/C++/CUDA extensions, manage them normally in your project's `pyproject.toml` / virtualenv (`uv run python output/Main/main.py` or `.venv/bin/python output/Main/main.py`).
- **Custom build directories & CoreFn:** `--output <dir>` to isolate generated Python packages and caches, and `--from-corefn` to compile from pre-generated TAST CoreFn instead of embedded `mu`.

</details>

## Performance

Benchmarks will be tracked continuously in [polypurs](https://github.com/0x000000000000000000001/polypurs) alongside [gopurs](https://github.com/0x000000000000000000001/gopurs), [purust](https://github.com/0x000000000000000000001/purust), [phpurs](https://github.com/0x000000000000000000001/phpurs), and [purjs](https://github.com/0x000000000000000000001/purjs).

### Runtime

*Benchmarks pending initial codegen milestone.*

`pypurs` will be measured across the shared 150+ benchmark suite in [polypurs](https://github.com/0x000000000000000000001/polypurs) on CPython 3.12+ / 3.13+ (and PyPy), compared against hand-written Python and `purs` JS. Key codegen targets include uncurried direct calls, tail-call loop lowering (`while`), compact `__slots__` / tuple ADT layouts, and typed IR specialization to minimize CPython frame and allocation overhead.

### Compilation

*Benchmarks pending initial codegen milestone.*

End-to-end cold and incremental compilation will be benchmarked on [`b8x`](https://github.com/0x000000000000000000001/b8x.pub) (2,700+ modules) against `purs → JS`, [Iris](https://github.com/purefunctor/purescript-iris), and the sibling native backends using embedded [mu](https://github.com/0x000000000000000000001/mu) and persistent early-cutoff caching.

## Using PureScript libraries (`pypurs-*`)

- **Pure PureScript libraries** (no JavaScript FFI) work directly from the PureScript Registry with no override.
- **Libraries with JavaScript FFI** (`prelude`, `effect`, `console`, `arrays`, `strings`, `aff`, `argonaut-core`, `node-*`, ...) will use their official `pypurs-*` Python ports under `workspace.extraPackages` in `spago.yaml`, then `spago fetch` once (or local `path:` checkouts with zero Spago).
- Core ports (including `Aff` on Python's built-in `asyncio` and `UUID` on stdlib `uuid`) will require **zero PyPI dependencies**, and compiling with `--main <Module>` will report any missing Python FFI bindings upfront.

## Why pypurs?

Python is the de facto lingua franca for AI/ML, data science, scientific computing, and automation, yet large Python codebases frequently suffer from dynamic-typing fragility, implicit `None`/mutation bugs, and brittle refactoring. `pypurs` brings PureScript's sound, algebraic type system directly to Python 3.12+ without giving up the Python ecosystem:

- **Unrivaled AI/ML, data, and native extension ecosystem**: call PyTorch, NumPy, SciPy, JAX, Polars, scikit-learn, Hugging Face, and C/C++/CUDA libraries directly from strongly typed PureScript, keeping algebraic data types, type classes, row polymorphism, and tracked effects in your application logic.
- **Super-optimized Python 3.12+ codegen**: leverages the full typed IR (`mu` + TAST `purescript-backend-optimizer`) to eliminate currying closures, lower tail recursion into flat `while` loops, specialize type-class dictionaries, and emit compact `__slots__` ADT representations tailored for CPython and PyPy.
- **Native `asyncio` behind `Aff`**: `Effect.Aff` maps directly onto Python's built-in `asyncio` event loop (`asyncio.Task` + `asyncio.CancelledError`) with zero external dependencies, interoperating cleanly with async Python libraries (`httpx`, `aiohttp`, `asyncpg`, FastAPI, ...).
- **Fast incremental compilation and flexible deploys**: embedded [mu](https://github.com/0x000000000000000000001/mu) frontend, persistent early-cutoff caching, `--watch` mode, clean modular `.py` packages or single-file `--bundle-only` scripts, and zero-ceremony `uv` / `pip` integration.
- **Ergonomic, idiomatic Python FFI**: bind ordinary type-annotated Python functions, `async def` coroutines, `dict`s/dataclasses, and native extensions directly, with no manual currying or async boilerplate.
- **Zero Node.js, zero npm, zero `purs`**: just `pypurs` and Python `3.12+`.
- **Built for multi-tier PureScript (`octopurs`)**: designed to plug directly into [octopurs](https://github.com/0x000000000000000000001/octopurs) alongside [gopurs](https://github.com/0x000000000000000000001/gopurs), [purust](https://github.com/0x000000000000000000001/purust), [purjs](https://github.com/0x000000000000000000001/purjs), [phpurs](https://github.com/0x000000000000000000001/phpurs), and [purwgsl](https://github.com/0x000000000000000000001/purwgsl), so PureScript apps can combine Go/Rust servers with Python AI/ML workers under one type system.

## Idiomatic Python FFI

*Planned FFI contract.* Implement a PureScript `foreign import` with ordinary type-annotated Python 3.12+ functions in a `.py` file beside your `.purs` module, with standard `import`s, helper functions, and **zero currying or async boilerplate**:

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
import httpx

def greet(name: str) -> str:
    return f"Hello from {name}"

def firstOr[T](fallback: T, xs: list[T]) -> T:
    return fallback if not xs else xs[0]

def logLine(msg: str) -> None:
    print(msg)  # pypurs wraps this as a lazy Effect automatically

async def fetchBodyImpl(url: str) -> dict[str, str | int]:
    # Runs as an asyncio Task; exceptions reject Aff; Aff cancellation raises
    # asyncio.CancelledError automatically; dicts adapt recursively to PureScript records.
    async with httpx.AsyncClient() as client:
        res = await client.get(url)
        return {"body": res.text, "status": res.status_code}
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

**How `pypurs` bridges the types automatically (planned design):**

- **Pure functions** stay uncurried and direct, with no manual closure wrappers.
- **Polymorphic functions** (`forall a.`) map cleanly to Python 3.12+ generics (`def f[T](...)`), with zero runtime imports.
- **`Effect`** runs lazily with no `lambda: ...` thunk boilerplate.
- **`EffectFnAff`** (lifted into `Aff` via `fromEffectFnAff`) runs as an **`asyncio.Task`**, maps Python exceptions to `Aff` errors, adapts `dict`s to PureScript records recursively, and wires `Aff` cancellation straight into `asyncio.CancelledError`.
- **Reserved Python keywords** (`from`, `in`, `class`, `lambda`, `pass`, ...) are escaped cleanly by the compiler so any PureScript identifier exports safely.

**Built for multi-backend PureScript.** Because `Effect` and `EffectFnAff` are standard PureScript contracts, each backend maps them to its own native async and cancellation model: `() =>` thunks, callbacks, and a manual `AbortController` canceler in JS, versus `async def` on `asyncio` and `CancelledError` in Python.

**Using PyPI packages (`uv` / `pip`):** pure PureScript apps (including `Aff`) need zero external Python packages. To call third-party libraries such as `torch`, `numpy`, `polars`, or `httpx`, add them to your project's `pyproject.toml` (with `uv add ...` or `pip install ...`) and run the compiled output inside your virtualenv.

Your `.py` and `.js` files can live side by side next to the exact same `.purs` module, and your `.py` file remains standard Python 3.12+ you can lint with `ruff`, type-check with `mypy` or `pyright`, and unit-test directly with `pytest`.

## Guides

Documentation and runnable examples will be published here as compiler milestones land:

| I want to… | Read |
| --- | --- |
| Build my first app (`pypurs init`, libraries, `uv`/`pip`) | Quickstart *(coming soon)* |
| Use PureScript libraries (`pypurs-*` ports & `extraPackages`) | Libraries guide *(coming soon)* |
| Migrate an existing JS PureScript project | Migration guide *(coming soon)* |
| Call Python & AI/ML libraries from PureScript | Python FFI guide *(coming soon)* |
| Browse runnable examples (CLI, asyncio HTTP, NumPy/PyTorch FFI) | Examples *(coming soon)* |
| Compare benchmarks across all PureScript backends | [polypurs](https://github.com/0x000000000000000000001/polypurs) |
| Combine Python with Go, Rust, JS, PHP, and WGSL in one codebase | [octopurs](https://github.com/0x000000000000000000001/octopurs) |
| Explore sibling PureScript backends | [gopurs](https://github.com/0x000000000000000000001/gopurs) · [purust](https://github.com/0x000000000000000000001/purust) · [purjs](https://github.com/0x000000000000000000001/purjs) · [phpurs](https://github.com/0x000000000000000000001/phpurs) · [purwgsl](https://github.com/0x000000000000000000001/purwgsl) |

## Editor and LSP

`pypurs` does not replace your editor's LSP. Keep using [`purescript-language-server`](https://github.com/nwolverson/purescript-language-server) (`purs ide`) or `purescript-analyzer` (`iris`) in VS Code, Cursor, Neovim, Emacs, Helix, or Zed.

- **Python-only FFI projects (no `.js` files):** set `"purescript.codegenTargets": ["corefn"]` in your editor's LSP settings (for example `.vscode/settings.json`). This stops `purs ide` from requiring `.js` FFI modules; `pypurs` will ignore upstream non-TAST `corefn.json` files automatically so both tools coexist cleanly in `output/` (or pass `--output <dir>` to isolate generated Python and caches in a separate build directory).
- **Build loop while editing (planned):** run `pypurs --dev --watch --main Main` in a terminal, or wire `pypurs` directly as your LSP build command (`pypurs` will emit `purs`-compatible `--json-errors` diagnostics):

```json
{
  "purescript.codegenTargets": ["corefn"],
  "purescript.buildCommand": "pypurs --dev --json-errors --main Main"
}
```

## Development

The repository is currently being bootstrapped. Planned development workflow:

```bash
git clone https://github.com/0x000000000000000000001/pypurs.git && cd pypurs
npm ci                # Install dev tools and build JS compiler host (bin/pypurs.js)
npm run build:native  # Autonomous native binary (mu + PBO + pypurs via purust + Rust)
npm test              # Run codegen, golden, and upstream PureScript passing suites
```

Contributions are very welcome (**AI-assisted contributions accepted**).

## Credits and license

Built on [mu](https://github.com/0x000000000000000000001/mu) and [Arista's purescript-backend-optimizer](https://github.com/aristanetworks/purescript-backend-optimizer), compiled natively via [purust](https://github.com/0x000000000000000000001/purust), and inspired by [purescript-native](https://github.com/andyarvanitis/purescript-native), [gopurs](https://github.com/0x000000000000000000001/gopurs), [phpurs](https://github.com/0x000000000000000000001/phpurs), [purjs](https://github.com/0x000000000000000000001/purjs), and [purescript-python](https://github.com/purescript-python/purescript-python).

MIT license
