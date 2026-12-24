# Compiler deep dive

This section documents each stage of the `pypurs` compiler pipeline:

- [Pipeline](compiler/pipeline.md): end-to-end compilation stages in Release and `--dev` modes.
- [TAST lowering](compiler/lowering.md): tuple ADT ABI, zero-IIFE statement hoisting, Int32 arithmetic, and direct Effect/ST loop lowering.
- [Optimization passes](compiler/passes.md): general `PyPass` transformations and semantics-preservation guarantees.
- [Python printing & runtime](compiler/printing.md): deterministic module printing, bundling, and `_ps/runtime.py`.
- [File emission](compiler/emission.md): atomic skip-if-unchanged writes and targeted `.pyc` invalidation.
- [Diagnostics](compiler/diagnostics.md): FFI validation, `--strict`, and `--json-errors`.
- [Source map](compiler/source-map.md): auto-generated inventory of all 69 PureScript compiler modules across 9 layers.
