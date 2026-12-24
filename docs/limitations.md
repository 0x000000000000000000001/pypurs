# Limitations

This page documents known semantic and runtime trade-offs in `pypurs` `v1.0.0`.

## Signed 32-bit `Int` arithmetic

PureScript `Int` is a signed 32-bit integer (`[-2147483648, 2147483647]`), whereas Python `int` has arbitrary precision. `pypurs` preserves exact PureScript 32-bit wrapping semantics (including IEEE-754 float64-to-Int32 multiplication overflow semantics matching `purs` JS), eliding redundant masks only when mathematically valid (ring homomorphisms and bounded operand proofs). For arbitrary-precision integers, use `pypurs-js-bigints` (`Data.BigInt`, backed directly by native Python `int`).

## UTF-16 code units vs Python Unicode strings

Python `str` is indexed by Unicode scalar value (code point), while PureScript `Data.String.CodeUnits` specifies UTF-16 code-unit indexing. `pypurs-strings` uses an O(1) `s.isascii()` fast path for ASCII strings and direct C `encode("utf-16-le", "surrogatepass")` for strings containing non-BMP characters (emojis / astral symbols) so UTF-16 semantics stay exact.

## CPython GIL and `Aff` concurrency

`pypurs-aff` runs `Effect.Aff` fibers cooperatively on Python's single-threaded `asyncio` event loop. This matches Node.js V8 and PHP Revolt for concurrent I/O, HTTP services, timers, and subprocesses (`Aff Operations` runs at `1.06x` of Node.js V8).

For CPU-bound multi-core workloads on standard CPython 3.12/3.13:

- **Native extensions (NumPy, PyTorch, Polars, SciPy, Rust/C extensions):** release the GIL automatically inside C/CUDA kernels and saturate all CPU cores or GPUs cleanly from PureScript.
- **Pure-Python CPU parallelism (`forkAff` over pure loops):** remains single-threaded under standard CPython's GIL. Free-threaded CPython (`3.13t` / `3.14t`, PEP 703) is planned for post-`v1.0.0`.

## CPython recursion limit

Tail-recursive functions and self-tail-recursive `Effect`/`ST` loops compile to flat Python `while True:` loops and use O(1) stack depth (verified past 100,000 iterations). Non-tail recursion (such as deep tree traversals over unbalanced structures) remains subject to CPython's `sys.getrecursionlimit()`.

## Alternative Python runtimes (PyPy, experimental JIT)

`pypurs` targets standard CPython 3.12 and 3.13 as Tier-1 runtimes. Emitted code is standard typed Python 3.12+ with zero C-API assumptions; formal CI validation on PyPy and CPython's experimental JIT is tracked for `v1.1+`.
