# ADR-0002: Python 3.12+ runtime ABI

## Status

Accepted

## Context

Python 3.12+ differs semantically from PureScript's reference JavaScript target
in several subtle ways: arbitrary-precision `int` with floor division,
`ZeroDivisionError` on float division by zero, `bool` subclassing `int`,
Unicode code point indexing vs UTF-16 code units, low recursion limit (`1000`),
and late binding in loop closures.

## Decision

The versioned `runtime.py` and emitted Python code enforce exact PureScript
semantics:

1. `Int` uses wrapping signed 32-bit semantics (`_i32`), Euclidean `int_div`
   and `int_mod` returning `0` on division by zero, and 32-bit bitwise ops.
2. `Number` uses IEEE-754 `float` with a guarded division helper producing
   `±inf` or `nan` on division by `0.0` instead of raising `ZeroDivisionError`.
3. `Unit` and nullary ADTs use dedicated immutable singletons; `None` is
   reserved for `Data.Nullable` and `void` FFI returns so `Maybe (Nullable a)`
   never collapses `Just null` into `Nothing`.
4. Non-nullary ADTs compile to lightweight classes with `__slots__` and zero
   `__dict__` overhead, enabling PEP 659 `LOAD_ATTR_SLOT` specialization and
   fast `type(x) is Ctor` discrimination.
5. `newtype` is erased at compile time; public records use `dict[str, Any]`.
6. Self and mutual tail recursion lower to flat `while True:` loops with local
   variables (`LOAD_FAST`), avoiding Python frame overhead and recursion limits.
7. `Effect a` exposes a 0-argument callable `Callable[[], A]` at boundaries,
   with unthunked internal `_e` companions; `Effect.Aff` runs on stdlib
   `asyncio` with zero PyPI dependencies.
8. `String` `Data.String.CodeUnits` uses an O(1) BMP fast path and exact
   UTF-16 surrogate-pair indexing when code points above `U+FFFF` are present.

## Consequences

- Pure PureScript applications require zero PyPI packages.
- Emitted Python 3.12+ passes `py_compile`, `ruff check`, and `mypy`.
- Bytecode stays monomorphic for CPython 3.12+ PEP 659 specialization and PyPy.
