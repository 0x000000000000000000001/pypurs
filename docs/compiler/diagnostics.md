# Diagnostics

`pypurs` validates sources and Python FFI bindings upfront before execution:

- **Type and syntax errors (`mu`):** reported with file paths, line/column spans, and optional `purs`-compatible `--json-errors` JSON output for seamless PureScript Language Server integration.
- **FFI diagnostics (`Pypurs.Build.FfiDiagnostics`):** verifies that every reachable `foreign import` has a matching Python definition (or `@pypurs_export` alias) in its companion `.py` module, flagging missing `.py` files, missing exports, and arity mismatches at compile time.
- **Strict mode (`--strict`):** promotes warnings to build failures for CI enforcement.
