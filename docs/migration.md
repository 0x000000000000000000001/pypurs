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
      ref: f8b2d986df6859464c30812c602901d6f730cbd3
    effect:
      git: https://github.com/0x000000000000000000001/pypurs-effect.git
      ref: 179e4a6975e87c1039025c48a9d8b2fdf6d71d28
    console:
      git: https://github.com/0x000000000000000000001/pypurs-console.git
      ref: 334f1404abf936c43009ab65ac563662fd44ac5c
    arrays:
      git: https://github.com/0x000000000000000000001/pypurs-arrays.git
      ref: 8a93bc6dbe7d83793b2af220972e962239910eaa
    strings:
      git: https://github.com/0x000000000000000000001/pypurs-strings.git
      ref: 315770966000b42b232cf0622491e5f1e13fcfab
    aff:
      git: https://github.com/0x000000000000000000001/pypurs-aff.git
      ref: 9418d2faa76adb58d1ec768a0a2289a0b73a948e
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
