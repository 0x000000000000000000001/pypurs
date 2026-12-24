# Migration guide

This guide covers migrating an existing PureScript JavaScript project to `pypurs` (or maintaining a dual JS + Python codebase).

## From a PureScript JavaScript project

### 1. Keep your `.purs` code unchanged

Pure PureScript modules compile directly with `pypurs` without modification. Pure registry packages (packages with no `.js` FFI files) continue to come straight from the PureScript Registry.

### 2. Override FFI libraries with `pypurs-*` ports

In `spago.yaml`, add `workspace.extraPackages` entries for every FFI library your project depends on (`prelude`, `effect`, `console`, `arrays`, `strings`, `aff`, `node-*`, ...):

<!-- pypurs:libraries-migration:start -->
Pinned revisions for `v1.0.0` from [`bootstrap-sources.json`](https://github.com/0x000000000000000000001/pypurs/blob/v1.0.0/bootstrap-sources.json) (see the [Libraries guide](libraries.md) for all 58 pinned core ports):

```yaml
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
    arrays:
      git: https://github.com/0x000000000000000000001/pypurs-arrays.git
      ref: da7b02cda0c8193b268841bde0280889f7e9205f
    strings:
      git: https://github.com/0x000000000000000000001/pypurs-strings.git
      ref: e80f43791ae1f10237553c2693216521c376ea4e
    aff:
      git: https://github.com/0x000000000000000000001/pypurs-aff.git
      ref: 154a36921ec28f99ddf567d84e5dfd7fa6de10b0
```
<!-- pypurs:libraries-migration:end -->

Run `spago fetch` once, then compile:

```bash
spago fetch
pypurs --main Main
python3 output/Main/main.py
```

### 3. Port project-local `.js` FFI files to `.py`

If your project defines its own `foreign import` modules in `src/Foo.js`, add a sibling `src/Foo.py` right next to `src/Foo.purs` and `src/Foo.js`. Both files can coexist peacefully so the same repository builds for both JavaScript and Python.

Quick translation checklist:

| JavaScript FFI (`src/Foo.js`) | Python FFI (`src/Foo.py`) |
| --- | --- |
| `export const add = a => b => a + b;` | `def add(a: int, b: int) -> int: return a + b` |
| `export const log = s => () => console.log(s);` | `def log(s: str) -> None: print(s)` |
| `export const fetchImpl = u => (err, ok) => { ... };` | `async def fetchImpl(u: str) -> str: ...` |
| `export const from = x => x;` | `@pypurs_export("from")\ndef from_(x): return x` |

`pypurs --main Main` checks every reachable `foreign import` at compile time and prints an actionable diagnostic if any `.py` binding is missing.

### 4. Configure your editor LSP

If you remove `.js` FFI files in a Python-only project, set `"purescript.codegenTargets": ["corefn"]` in `.vscode/settings.json` so `purs ide` does not require `.js` companion files. See the [Editor and LSP](../README.md#editor-and-lsp) section in the README.
