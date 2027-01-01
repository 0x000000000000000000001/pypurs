# Quickstart

This guide walks through installing `pypurs`, compiling your first PureScript program to typed Python 3.12+, adding PureScript libraries (`pypurs-*`), and integrating PyPI packages with `uv` or `pip`.

## 1. Install pypurs

Install (or update) the standalone native binary (zero Node.js, zero `purs`, SHA-256 verified):

```bash
curl -fsSL https://raw.githubusercontent.com/0x000000000000000000001/pypurs/main/install.sh | sh
pypurs --version
```

You only need **Python 3.12 or 3.13** to execute compiled output (`python3 --version`). Pure PureScript applications require zero PyPI packages.

## 2. Create and run a zero-dependency project

```bash
pypurs init hello
cd hello
pypurs --main Main
python3 output/Main/main.py
```

For a single self-contained Python file (ideal for scripts, AWS Lambda, or minimal containers):

```bash
pypurs --main Main --bundle-only
python3 output/Main/main.bundle.py
```

For fast incremental iteration while editing:

```bash
pypurs --dev --watch --main Main
```

## 3. Add PureScript libraries (`pypurs-*` ports)

Pure PureScript libraries (without JavaScript FFI) work directly from the PureScript Registry with no override. Libraries that ship JavaScript FFI (`prelude`, `effect`, `console`, `arrays`, `strings`, `aff`, `node-*`, ...) use their official `pypurs-*` Python ports.

### Option A: Spago workspace (`spago.yaml`)

Add the needed ports under `workspace.extraPackages` and run `spago fetch` once:

<!-- pypurs:libraries-spago:start -->
```yaml
package:
  name: my-app
  dependencies:
    - prelude
    - effect
    - console

workspace:
  packageSet:
    registry: 77.10.1
  extraPackages:
    prelude:
      git: https://github.com/0x000000000000000000001/pypurs-prelude.git
      ref: c93e4707ae89c87f2a22a298d420a3db749e6ea1
    effect:
      git: https://github.com/0x000000000000000000001/pypurs-effect.git
      ref: 0126651edd01e9653ed55f1af9c827f2a12062a2
    console:
      git: https://github.com/0x000000000000000000001/pypurs-console.git
      ref: 85d1ce49c5ce41f8767f51e52934982db544d564
```
<!-- pypurs:libraries-spago:end -->

Then compile and run directly with `pypurs`:

```bash
spago fetch
pypurs --main Main
python3 output/Main/main.py
```

### Option B: Local `path:` checkouts (zero Node.js, zero Spago)

Clone the needed ports next to your project and reference them via `path:` in `spago.yaml`:

<!-- pypurs:libraries-clone:start -->
```bash
cd ..
git clone https://github.com/0x000000000000000000001/pypurs-prelude.git
git -C pypurs-prelude checkout --detach c93e4707ae89c87f2a22a298d420a3db749e6ea1
git clone https://github.com/0x000000000000000000001/pypurs-effect.git
git -C pypurs-effect checkout --detach 0126651edd01e9653ed55f1af9c827f2a12062a2
git clone https://github.com/0x000000000000000000001/pypurs-console.git
git -C pypurs-console checkout --detach 85d1ce49c5ce41f8767f51e52934982db544d564
cd hello
```
<!-- pypurs:libraries-clone:end -->

See the [Libraries guide](libraries.md) for all 58 pinned `pypurs-*` ports.

## 4. Use PyPI packages (`uv`, `pip`, `pyproject.toml`)

Pure PureScript apps (including `Aff` on `asyncio`, `UUID`, `JSON`, `BigInt`, and `node-http` / `sqlite3`) need zero PyPI packages.

To call third-party Python packages such as `numpy`, `torch`, `polars`, `httpx`, or `pydantic`:

1. Create a standard `pyproject.toml` and sync your environment (`uv sync` or `python3 -m venv .venv && .venv/bin/pip install ...`).
2. Import the library normally inside a sibling `.py` FFI module next to your `.purs` file.
3. Compile with `pypurs --main Main` and run inside your virtual environment (`uv run python output/Main/main.py` or `.venv/bin/python output/Main/main.py`).

See [Idiomatic Python FFI](ffi-idiomatic.md), [uv packages FFI example](../examples/uv-packages-ffi/README.md), and the [AI/ML NumPy & PyTorch example](../examples/ai-ml-numpy-torch/README.md).
