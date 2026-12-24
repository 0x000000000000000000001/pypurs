# Python printing and runtime

`Pypurs.Printer`, `Pypurs.Printer.Literals`, and `Pypurs.Printer.Runtime` render `PyAst` into readable, deterministic, PEP 8 / `ruff`-clean Python 3.12+ source code:

- Every emitted module starts with `from __future__ import annotations`.
- Module names are mangled deterministically under `output/_ps/m_<Module>.py` (avoiding collisions with Python standard library module names such as `math`, `json`, `sys`, `string`, `types`, `random`, or `io`).
- Companion FFI modules are embedded cleanly alongside generated wrappers (`@pypurs_export`, `Effect`, `EffectFnN`, `async def` `EffectFnAff`).
- `output/_ps/runtime.py` contains only zero-dependency Python 3.12+ stdlib helpers (`UNIT`, `_i32`, IEEE-754 float division, `asyncio` `run_main`, `pypurs_export`, `pypurs_aff_from_coro`).
- `--bundle` and `--bundle-only` topologically sort all reachable modules and emit a single standalone `output/<Main>/main.bundle.py` with only the runtime helpers actually needed.
