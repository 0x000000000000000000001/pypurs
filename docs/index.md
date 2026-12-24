# pypurs documentation

`pypurs` compiles PureScript to typed Python 3.12+ using the embedded `mu`
micro-compiler and the typed `purescript-backend-optimizer` (PBO) pipeline.

## Architecture and decisions

- [Architectural decision records](decisions/README.md)
  - [ADR-0001: Optimization passes are pure](decisions/ADR-0001-passes-are-pure.md)
  - [ADR-0002: Python 3.12+ runtime ABI](decisions/ADR-0002-python312-runtime-abi.md)
  - [ADR-0003: Idiomatic Python FFI](decisions/ADR-0003-idiomatic-python-ffi.md)
  - [ADR-0004: Budgets are safety valves](decisions/ADR-0004-budgets-are-safety-valves.md)
  - [ADR-0005: Cache key and early cutoff](decisions/ADR-0005-cache-key-and-early-cutoff.md)
