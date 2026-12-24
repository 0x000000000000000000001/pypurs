# Compiler pipeline

`pypurs` runs a single-process pipeline from PureScript source files to typed Python 3.12+ output:

1. **Workspace discovery (`Pypurs.Frontend.SpagoSources`):** parses `spago.yaml` and `spago.lock` (or reads `--from-corefn` when explicitly requested) and discovers all workspace and dependency `.purs` and companion `.py` sources.
2. **Embedded `mu` frontend (`Pypurs.Frontend.Compile`):** parses, type-checks, and produces typed CoreFn / TAST directly in memory without invoking external `purs`, backed by `.mu-cache` for instant incremental runs.
3. **Reachability pruning (`Main.Selection`):** computes the transitive dependency graph starting from `--main <Module>` and skips unreachable modules.
4. **Modular binary cache v3 lookup (`Pypurs.Build.ModuleCache`):** checks content-addressed source, FFI, toolchain, and upstream `StubCache` hashes; cache hits skip optimization and codegen completely.
5. **PBO optimization (`PureScript.Backend.Optimizer.*`):** runs typed-AST inlining, beta-reduction, and specialization in Release mode (skipped in `--dev` for minimal compile latency).
6. **TAST lowering (`Pypurs.CodeGen.*`):** lowers optimized expressions, pattern matches, TCO loops, Effect/ST chains, and intrinsics into `PyAst`.
7. **Python AST passes (`Pypurs.PyPass.Pipeline`):** applies general semantics-preserving `PyAst -> PyAst` optimizations in Release mode.
8. **Printing & emission (`Pypurs.Printer`, `Pypurs.Build.FileEmission`):** prints deterministic Python 3.12+ modules (and/or a single-file bundle), skips unchanged files on disk, and invalidates stale `__pycache__/*.pyc` entries for modified files.
