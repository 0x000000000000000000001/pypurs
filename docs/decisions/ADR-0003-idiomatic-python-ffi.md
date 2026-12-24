# ADR-0003: Idiomatic Python FFI

## Status

Accepted

## Context

Python developers expect to write standard, type-annotated Python 3.12+ files
that work directly with `ruff`, `mypy`/`pyright`, `pytest`, `uv`/`pip`, and
native C/C++/CUDA extensions without manual currying or async callback glue.

## Decision

A sibling `.py` file beside `Foo.purs` defines ordinary Python functions and
constants matched against `foreign import` declarations using TAST types:

- Pure functions stay direct and uncurried; polymorphic functions use PEP 695
  generics (`def f[T](...)`); currying wrappers are synthesized by `pypurs`.
- `Effect` imports wrap ordinary synchronous Python functions lazily and map
  `None` return values to `Unit`.
- `FnN` / `EffectFnN` imports call direct N-argument Python functions.
- `EffectFnAff` imports accept `async def` coroutines (run as `asyncio.Task`,
  mapping exceptions to `Aff` rejection and cancellation to
  `asyncio.CancelledError`) and recursively adapt `dict` results to records.
- `ArrayBuffer` and `Uint8Array` map to `bytes` / `bytearray` / `memoryview`
  for zero-copy PEP 3118 buffer interoperability with NumPy, PyTorch, and
  Polars.
- Reserved Python keywords can be exported cleanly via `@pypurs_export("name")`.

## Consequences

- `.py` and `.js` FFI files coexist beside the same `.purs` module.
- FFI modules remain valid standalone Python testable with `pytest`.
- Reviewed core stdlib FFI files may additionally opt into SHA-256-verified
  compiler intrinsics with automatic fallback if modified.
