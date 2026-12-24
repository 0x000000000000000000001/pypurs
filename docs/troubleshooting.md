# Troubleshooting

## Missing Python FFI module or export

**Symptom:** `pypurs` reports a missing `.py` FFI file or missing foreign binding for a package such as `prelude`, `arrays`, or `aff`.

**Fix:** Ensure every PureScript dependency that ships JavaScript FFI is overridden with its `pypurs-*` port under `workspace.extraPackages` in `spago.yaml`, then run `spago fetch`. See the [Libraries guide](libraries.md) for the full copy-pasteable snippet.

## `purs ide` complains about missing `.js` files

**Symptom:** Your editor's PureScript Language Server reports missing `.js` FFI modules for modules where you only wrote `.py` FFI.

**Fix:** Set `"purescript.codegenTargets": ["corefn"]` in `.vscode/settings.json` (or your editor's LSP config). `pypurs` ignores non-TAST `corefn.json` files automatically.

## Python version older than 3.12

**Symptom:** `SyntaxError` on `type` / PEP 695 syntax or runtime errors on Python 3.9/3.10/3.11.

**Fix:** Run generated output with Python 3.12 or 3.13 (`python3.13 output/Main/main.py` or inside a `uv` environment). On macOS, avoid Apple's system `/usr/bin/python3` (3.9) and use Homebrew `python3.13` / `python3.12` or `uv`.

## Stale bytecode cache (`.pyc`)

`pypurs` automatically deletes targeted `__pycache__/<stem>.*.pyc` files whenever a generated `.py` file changes on disk, preventing CPython same-second same-size `.pyc` staleness. If you manually edit generated files under `output/`, pass `python3 -B` or delete `output/_ps/__pycache__/`.

## Inspecting build cache behavior

Pass `--verbose` or `--profile-build` to inspect cache hits, misses, and per-phase timings, or pass `--no-cache` to force a full rebuild of all reachable modules:

```bash
pypurs --main Main --verbose --no-cache
```

## Deep non-tail recursion (`RecursionError`)

Tail-recursive functions compile to flat `while True:` loops. If a genuinely non-tail-recursive algorithm exceeds CPython's default stack depth (1,000 frames), either rewrite it in tail-recursive / `tailRec` form or raise the limit in a small FFI helper (`sys.setrecursionlimit(...)`).
