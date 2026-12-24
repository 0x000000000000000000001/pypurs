# Runtime ABI and FFI contract

This document specifies the versioned Python 3.12+ runtime ABI emitted by `pypurs` (`pypurs-cache-v3`).

## Primitive representations

| PureScript type | Python 3.12+ runtime type | Notes |
| --- | --- | --- |
| `Int` | `int` | Signed 32-bit wrapping arithmetic (`[-2^31, 2^31 - 1]`). Multiplication matches PureScript/JS IEEE-754 float64-to-Int32 semantics (`_i32(int(float(a) * float(b)))`), with exact integer fast-path when bounded by `\|k\| <= 4194304`. |
| `Number` | `float` | IEEE-754 double precision (`NaN`, `-0.0`, `±inf` preserved; division by `0.0` yields `±inf` or `nan` without raising `ZeroDivisionError`). |
| `Boolean` | `bool` | Strictly `True` / `False`. Runtime helpers preserve `bool` isolation from `int` (avoiding `True == 1` pitfalls in JSON / dynamic checks). |
| `Char` | `str` (length 1) | Single Python Unicode character string. |
| `String` | `str` | Native Python `str`. `Data.String.CodeUnits` implements exact UTF-16 code-unit semantics (fast O(1) `str.isascii()` path + direct C `encode("utf-16-le", "surrogatepass")` for non-BMP surrogate pairs). |
| `Array a` | `list[a]` | Native Python `list`; PureScript treats arrays as immutable values unless mutated inside `Data.Array.ST`. |
| `Record r` | `dict[str, Any]` | Native Python `dict` keyed by field name. Record updates create shallow copies unless proven uniquely owned by `TcoRecordOpt`. |
| `Unit` | `_rt.UNIT` | Singleton sentinel (`object()`) exported by `runtime.py`. |

## Algebraic data types (Tuple ABI)

`pypurs` compiles ADTs to compact Python tuples with zero per-constructor class or `__init__` overhead:

- **Sum types (`data Maybe a = Nothing \| Just a`):**
  - 0-arity constructors are pre-allocated module-level singletons: `Nothing = (0,)`.
  - N-arity constructors construct tagged tuples: `(tag, field0, field1, ...)`, for example `(1, x)` for `Just x`.
  - Tag dispatch uses direct integer indexing `x[0] == 1`.
- **Single-constructor product types (`data Tuple a b = Tuple a b`):**
  - Represented as untagged tuples `(field0, field1, ...)` for minimal allocation and instant field indexing `x[0]`, `x[1]`.
- **`newtype`:** Completely erased at runtime (zero wrapper overhead).

## Effects and async (`Aff`)

- **`Effect a`:** A 0-argument Python callable `() -> a`. Inside `pypurs`-generated modules, hot internal `Effect` chains use direct unboxed `_e` worker calls to avoid intermediate thunk allocations while preserving the `() -> a` contract at module boundaries.
- **`Effect.Aff`:** Backed by Python's standard library `asyncio` event loop (`_rt.run_main` runs the entrypoint and drains pending `Aff` tasks cleanly, forwarding `SIGINT` / `SIGTERM` cancellation).
- **`EffectFnAff a`:** Native `async def` FFI functions are wrapped automatically to integrate with `Aff` fiber cancellation (`asyncio.CancelledError`) and exception propagation.

## Runtime helper module (`_ps/runtime.py`)

Modular output places shared helpers in `output/_ps/runtime.py` (`from . import runtime as _rt`). Bundle output (`--bundle` / `--bundle-only`) embeds only the helpers actually referenced by the program into a single standalone Python file.
