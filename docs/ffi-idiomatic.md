# Idiomatic Python FFI

`pypurs` lets you implement PureScript `foreign import` declarations using ordinary, typed Python 3.12+ functions in a `.py` file right beside your `.purs` module. There is no `$exports` dictionary boilerplate, no manual currying wrappers, and no callback plumbing for `asyncio`.

## Example

```purescript
-- src/Greet.purs
module Greet where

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
from __future__ import annotations

import asyncio
import urllib.request


def greet(name: str) -> str:
    return f"Hello from {name}"


def firstOr[T](fallback: T, xs: list[T]) -> T:
    return fallback if not xs else xs[0]


def logLine(msg: str) -> None:
    print(msg)


async def fetchBodyImpl(url: str) -> dict[str, object]:
    def _fetch() -> tuple[str, int]:
        with urllib.request.urlopen(url, timeout=10) as resp:
            return resp.read().decode("utf-8"), resp.status

    body, status = await asyncio.to_thread(_fetch)
    return {"body": body, "status": status}
```

## Automatic bridging rules

1. **Pure functions (`a -> b -> c`):** Write a normal multi-argument Python `def f(a, b)`. `pypurs` synthesizes curried wrappers automatically when called partially and calls `f(a, b)` directly when saturated.
2. **Constants (`foreign import pi :: Number`):** Assign a normal module-level Python constant (`pi = 3.141592653589793`).
3. **`Effect a` (`a -> Effect b`):** Write an ordinary Python `def logLine(msg: str) -> None`. `pypurs` automatically wraps it as a lazy 0-argument `Effect` thunk so side effects only run when executed.
4. **`EffectFnN` (`EffectFn2 a b c`):** Write a normal `def f(a, b)` matching the exact uncurried arity.
5. **`EffectFnAff a` (`a -> EffectFnAff b`):** Write a native `async def` coroutine. `pypurs` bridges it onto the `asyncio` event loop behind `Effect.Aff`:
   - Returning a value resolves the `Aff`.
   - Raising any `Exception` rejects the `Aff` with an `Error`.
   - Cancelling the `Aff` fiber cancels the underlying `asyncio.Task` (`asyncio.CancelledError`).
6. **Reserved Python keywords (`class`, `from`, `import`, `lambda`, `pass`, `in`, ...):** Decorate a valid Python identifier with `@pypurs_export("from")`:

```python
from .runtime import pypurs_export

@pypurs_export("from")
def from_value(x: int) -> int:
    return x
```

## Zero-copy AI / ML and native extensions

Because PureScript arrays, records, `bytes`, and opaque `foreign import data` handles pass directly to Python without serialization, you can keep domain logic, validation, and ADTs in PureScript while delegating tensor or dataframe kernels to `memoryview`, NumPy, PyTorch, or Polars (releasing CPython's GIL inside C/CUDA kernels).

See the runnable [Hello FFI](../examples/hello-ffi/README.md), [uv Packages FFI](../examples/uv-packages-ffi/README.md), and [AI/ML NumPy & PyTorch](../examples/ai-ml-numpy-torch/README.md) examples.

## Tooling compatibility

Your `.py` FFI files are standard Python 3.12+ modules:

- Lint and format them with `ruff check` and `ruff format`.
- Type-check them with `mypy` or `pyright`.
- Unit-test them directly with `pytest`.
- Keep `.py` and `.js` side by side next to the exact same `.purs` module for multi-backend PureScript repositories.
