# Source map

Generated from module headers by `npm run docs:source-map` (70 modules across 9 architectural layers). Do not edit by hand; `npm run check:source-map` fails when this page is stale.

## Layers

| Layer | Namespace | Modules | Responsibility |
| --- | --- | ---: | --- |
| [CLI & Orchestration](#cli-orchestration) | `Main`, `Main.*` | 7 | CLI entry points, option parsing, workspace preparation, project scaffolding, build orchestration, watch mode, and output emission. |
| [Core Leaf Modules](#core-leaf-modules) | `Pypurs.Budget`, `Pypurs.Hash`, `Pypurs.RuntimeNames` | 3 | Shared numeric safety valves, SHA-256 content fingerprints, and canonical Python runtime helper identifiers available to every layer. |
| [Python AST](#python-ast) | `Pypurs.PyAst`, `Pypurs.PyAst.*` | 2 | Typed Python 3.12+ AST definitions, keyword escaping, and mangled identifier names. |
| [Frontend](#frontend) | `Pypurs.Frontend.*` | 12 | Embedded `mu` compiler coordination, typed-module bridging, host capabilities, and Spago workspace source resolution. |
| [Foreign Function Interface](#foreign-function-interface) | `Pypurs.Foreign.*` | 3 | Idiomatic Python FFI scanning, `@pypurs_export` and `async def` wrapper generation, and companion `.py` file resolution. |
| [Code Generation](#code-generation) | `Pypurs.CodeGen.*` | 13 | TAST-to-Python lowering, TCO loop synthesis, binding groups, primitive/Int32/string/array/ST intrinsics, and direct Effect/ST loops. |
| [Python AST Optimization Passes](#python-ast-optimization-passes) | `Pypurs.PyPass.*` | 9 | Post-lowering Python AST optimization pipeline: loop capture freezing, lambda lifting, self-tail-rec lowering, Maybe deforestation, TCO record ownership, scalar induction, thunk fusion, and dead-local cleanup. |
| [Printer & Runtime](#printer-runtime) | `Pypurs.Printer`, `Pypurs.Printer.*` | 3 | Typed Python 3.12+ module, bundle, literal, entrypoint, and shared zero-dependency stdlib runtime rendering. |
| [Build, Cache & Parallel Execution](#build-cache-parallel-execution) | `Pypurs.Build.*` | 18 | Content-addressed modular binary cache v3, stub cache, early cutoff validation, targeted `.pyc` invalidation, build profiling, parallel workers, and watch polling. |

## CLI & Orchestration

CLI entry points, option parsing, workspace preparation, project scaffolding, build orchestration, watch mode, and output emission.

| Module | Responsibility |
| --- | --- |
| [`Main`](../../src/Main.purs) | Main CLI driver for pypurs: embedded mu frontend (or --from-corefn), PBO optimization, modular cache v2, and typed Python 3.12+ code generation. |
| [`Main.Generate`](../../src/Main/Generate.purs) | Parallel & incremental build driver backed by PBO's parallel builder and observation-driven modular disk cache v2 with early cutoff. |
| [`Main.Generate.Emit`](../../src/Main/Generate/Emit.purs) | Shared output emission, restoration, and PBO builder configuration helpers. |
| [`Main.Init`](../../src/Main/Init.purs) | `pypurs init [dir] [--force]` zero-dependency starter project scaffolder. |
| [`Main.Options`](../../src/Main/Options.purs) | CLI option parsing, usage help, and version identity for pypurs. |
| [`Main.Selection`](../../src/Main/Selection.purs) | Select target main modules and prune CoreFn modules to their reachable import closure. |
| [`Main.Watch`](../../src/Main/Watch.purs) | Foreground `--watch` rebuild loop for `.purs` and `.py` source files. |

## Core Leaf Modules

Shared numeric safety valves, SHA-256 content fingerprints, and canonical Python runtime helper identifiers available to every layer.

| Module | Responsibility |
| --- | --- |
| [`Pypurs.Budget`](../../src/Pypurs/Budget.purs) | Centralized numeric safety valves and compiler budgets for pypurs. |
| [`Pypurs.Hash`](../../src/Pypurs/Hash.purs) | Pure SHA-256 content fingerprinting helpers (no compiler layer dependencies). |
| [`Pypurs.RuntimeNames`](../../src/Pypurs/RuntimeNames.purs) | Canonical identifiers and runtime helper names shared by PyAst, PyPass, and Printer. |

## Python AST

Typed Python 3.12+ AST definitions, keyword escaping, and mangled identifier names.

| Module | Responsibility |
| --- | --- |
| [`Pypurs.PyAst`](../../src/Pypurs/PyAst.purs) | Typed Python 3.12+ AST and dependency/runtime usage collector for pypurs. |
| [`Pypurs.PyAst.Names`](../../src/Pypurs/PyAst/Names.purs) | Valid Python 3.12+ identifier escaping, keyword protection, and injective module mangling. |

## Frontend

Embedded `mu` compiler coordination, typed-module bridging, host capabilities, and Spago workspace source resolution.

| Module | Responsibility |
| --- | --- |
| [`Pypurs.Frontend.Compile`](../../src/Pypurs/Frontend/Compile.purs) | Discover, compile, and lazily restore typed source modules for pypurs. |
| [`Pypurs.Frontend.Materialize`](../../src/Pypurs/Frontend/Materialize.purs) | Thread-safe lazy `mu` cache materializer for on-demand CoreFn restoration. |
| [`Pypurs.Frontend.MuBridge`](../../src/Pypurs/Frontend/MuBridge.purs) | Convert Mu typed modules to PBO while retaining shared type metadata. |
| [`Pypurs.Frontend.MuHost`](../../src/Pypurs/Frontend/MuHost.purs) | Host services and native acceleration facade used by the embedded Mu frontend. |
| [`Pypurs.Frontend.MuHost.Dag`](../../src/Pypurs/Frontend/MuHost/Dag.purs) | Parallel DAG scheduling, topological planning and hashing FFI for MuHost. |
| [`Pypurs.Frontend.MuHost.Fs`](../../src/Pypurs/Frontend/MuHost/Fs.purs) | Filesystem, glob expansion, console output and async writer FFI for MuHost. |
| [`Pypurs.Frontend.MuHost.Pack`](../../src/Pypurs/Frontend/MuHost/Pack.purs) | Binary externs packfile and cold-cache storage FFI for MuHost. |
| [`Pypurs.Frontend.MuHost.Perf`](../../src/Pypurs/Frontend/MuHost/Perf.purs) | Pointer memoization, string interning, parsing and Unicode FFI for MuHost. |
| [`Pypurs.Frontend.Path`](../../src/Pypurs/Frontend/Path.purs) | Pure path normalization and order-preserving deduplication helpers. |
| [`Pypurs.Frontend.SpagoLock`](../../src/Pypurs/Frontend/SpagoLock.purs) | Decode spago.lock metadata and resolve transitive package dependencies. |
| [`Pypurs.Frontend.SpagoSources`](../../src/Pypurs/Frontend/SpagoSources.purs) | Resolve source files, FFI package roots and warning settings from Spago metadata. |
| [`Pypurs.Frontend.SpagoYaml`](../../src/Pypurs/Frontend/SpagoYaml.purs) | Extract warning filters and extra package paths from spago.yaml. |

## Foreign Function Interface

Idiomatic Python FFI scanning, `@pypurs_export` and `async def` wrapper generation, and companion `.py` file resolution.

| Module | Responsibility |
| --- | --- |
| [`Pypurs.Foreign.Bridge`](../../src/Pypurs/Foreign/Bridge.purs) | Synthesize Python FFI wrapper declarations from TAST ExprType and scanned `.py` metadata. |
| [`Pypurs.Foreign.PyFiles`](../../src/Pypurs/Foreign/PyFiles.purs) | Discover and read sibling Python FFI `.py` files alongside `.purs` modules. |
| [`Pypurs.Foreign.Scan`](../../src/Pypurs/Foreign/Scan.purs) | Scan idiomatic Python 3.12+ FFI files for top-level defs, async defs, multi-line signatures, constants, `@pypurs_export("...")` aliases, and `# pypurs: raw` pragmas. |

## Code Generation

TAST-to-Python lowering, TCO loop synthesis, binding groups, primitive/Int32/string/array/ST intrinsics, and direct Effect/ST loops.

| Module | Responsibility |
| --- | --- |
| [`Pypurs.CodeGen.Convert`](../../src/Pypurs/CodeGen/Convert.purs) | Top-level PBO BackendModule to PyModule translator for pypurs. |
| [`Pypurs.CodeGen.Convert.Bindings`](../../src/Pypurs/CodeGen/Convert/Bindings.purs) | Top-level binding emitters (uncurried, effect-direct, lazy, and plain) for Convert. |
| [`Pypurs.CodeGen.Convert.Block`](../../src/Pypurs/CodeGen/Convert/Block.purs) | Lower PBO statement blocks, Let/LetRec, Branches, Effects, and native Python loops. |
| [`Pypurs.CodeGen.Convert.Env`](../../src/Pypurs/CodeGen/Convert/Env.purs) | Shared CodeGen environment, constructor metadata, naming, and statement accumulator. |
| [`Pypurs.CodeGen.Convert.Expr`](../../src/Pypurs/CodeGen/Convert/Expr.purs) | Lower PBO TcoExpr expressions in expression position to Python 3.12+ AST. |
| [`Pypurs.CodeGen.Convert.Local`](../../src/Pypurs/CodeGen/Convert/Local.purs) | Local binding, Effect step, and function classification helpers for Block lowering. |
| [`Pypurs.CodeGen.Convert.Loops`](../../src/Pypurs/CodeGen/Convert/Loops.purs) | Lower Effect/ST native loop calls (`for`, `forE`, `foreach`, `foreachE`, `while`, `untilE`). |
| [`Pypurs.CodeGen.Convert.Tco`](../../src/Pypurs/CodeGen/Convert/Tco.purs) | Single and mutual tail-call optimization (TCO) lowering to Python `while True:` loops. |
| [`Pypurs.CodeGen.Foreign`](../../src/Pypurs/CodeGen/Foreign.purs) | Python-specific PBO foreign evaluation semantics. |
| [`Pypurs.CodeGen.Intrinsics`](../../src/Pypurs/CodeGen/Intrinsics.purs) | General, semantics-preserving Python 3.12+ intrinsics for canonical PureScript stdlib calls. |
| [`Pypurs.CodeGen.Intrinsics.String`](../../src/Pypurs/CodeGen/Intrinsics/String.purs) | General ASCII-fast-path / UTF-16-exact string intrinsics for Data.String.CodeUnits. |
| [`Pypurs.CodeGen.Normalize`](../../src/Pypurs/CodeGen/Normalize.purs) | Normalize a TAST `NeutralExpr` before TCO analysis and Python codegen: erase `Typed` / `TypeApp` wrappers, flatten nested `Abs` and `App` spines, and expose tail-position boolean short-circuiting (`&&` / `\|\|`) as `Branch` inside recursive functions so `Tco.analyze` lowers `eq`/`all`/`any` to loops. |
| [`Pypurs.CodeGen.PrimOp`](../../src/Pypurs/CodeGen/PrimOp.purs) | Lower PBO BackendOperator primitives to exact, inline Python 3.12+ expressions. |

## Python AST Optimization Passes

Post-lowering Python AST optimization pipeline: loop capture freezing, lambda lifting, self-tail-rec lowering, Maybe deforestation, TCO record ownership, scalar induction, thunk fusion, and dead-local cleanup.

| Module | Responsibility |
| --- | --- |
| [`Pypurs.PyPass.DeadLocal`](../../src/Pypurs/PyPass/DeadLocal.purs) | Pure Python AST cleanup pass: strips redundant trailing `continue` in `while` loops and drops unused local pure `lambda`/`def` bindings inside functions. |
| [`Pypurs.PyPass.FlattenDeepExpr`](../../src/Pypurs/PyPass/FlattenDeepExpr.purs) | Mandatory Python AST safety pass: flattens expressions whose delimiter nesting depth exceeds CPython's PEG parser safety margin (`MAXLEVEL = 200`). |
| [`Pypurs.PyPass.FreezeLoopCaptures`](../../src/Pypurs/PyPass/FreezeLoopCaptures.purs) | Pure Python AST pass that freezes loop-mutated free variables captured by `PyLambda` or `PyDef` inside `while` / `for` loops (including TCO loops), preventing Python's late-binding closure capture bug. |
| [`Pypurs.PyPass.LambdaLift`](../../src/Pypurs/PyPass/LambdaLift.purs) | Pure Python AST pass that lambda-lifts deeply nested `def` declarations to module top-level so emitted Python stays well below CPython's hard MAXINDENT = 100 parser limit for arbitrarily deep monadic `do` chains. |
| [`Pypurs.PyPass.LoopOpt`](../../src/Pypurs/PyPass/LoopOpt.purs) | Pure Python AST loop optimizations: 1. ScalarInduction: closed-form affine/triangular Int32 TCO accumulators (guarded n >= 0). |
| [`Pypurs.PyPass.MaybeDeforest`](../../src/Pypurs/PyPass/MaybeDeforest.purs) | Pure Python AST pass eliminating ephemeral `Maybe` tuple allocations when immediately produced as `((1, val) if cond else (0,))` and consumed by tag match. |
| [`Pypurs.PyPass.Pipeline`](../../src/Pypurs/PyPass/Pipeline.purs) | Pure Python AST pass pipeline (`SelfTailRec` -> `MaybeDeforest` -> `FreezeLoopCaptures` -> `LoopOpt` -> `TcoRecordOpt` -> `LambdaLift` -> `DeadLocal` -> `FlattenDeepExpr`). |
| [`Pypurs.PyPass.SelfTailRec`](../../src/Pypurs/PyPass/SelfTailRec.purs) | Pure Python AST pass converting direct self-tail-recursive functions (including `Effect`/`ST` `_e` workers) into `while True:` loops. |
| [`Pypurs.PyPass.TcoRecordOpt`](../../src/Pypurs/PyPass/TcoRecordOpt.purs) | Pure Python AST pass that scalarizes/updates uniquely owned TCO record accumulators in place after cloning the updated dict spine once on entry, preserving full caller immutability and read-before-write semantics. |

## Printer & Runtime

Typed Python 3.12+ module, bundle, literal, entrypoint, and shared zero-dependency stdlib runtime rendering.

| Module | Responsibility |
| --- | --- |
| [`Pypurs.Printer`](../../src/Pypurs/Printer.purs) | Pretty-printer for Python 3.12+ AST: modular files, entrypoints, and single-file bundles. |
| [`Pypurs.Printer.Literals`](../../src/Pypurs/Printer/Literals.purs) | Python 3.12+ literal and operator formatting helpers. |
| [`Pypurs.Printer.Runtime`](../../src/Pypurs/Printer/Runtime.purs) | Shared Python 3.12+ runtime module emitter (`output/_ps/runtime.py`). |

## Build, Cache & Parallel Execution

Content-addressed modular binary cache v3, stub cache, early cutoff validation, targeted `.pyc` invalidation, build profiling, parallel workers, and watch polling.

| Module | Responsibility |
| --- | --- |
| [`Pypurs.Build.CacheBin`](../../src/Pypurs/Build/CacheBin.purs) | Binary wire primitives, string interning, ExprType DAG table, sectioned cache I/O, and thread-safe runtime state for the modular module cache. |
| [`Pypurs.Build.CacheWire`](../../src/Pypurs/Build/CacheWire.purs) | Sectioned binary wire codecs for pypurs modular cache v2 metadata, emitted Python payloads (modular + bundle block), and PBO implementations with per-binding SHA-256 hashes for early cutoff. |
| [`Pypurs.Build.CacheWire.Analysis`](../../src/Pypurs/Build/CacheWire/Analysis.purs) | Binary wire codecs for PBO `BackendAnalysis`, `Usage`, `DataTypeMeta`, and `ExternImpl` records. |
| [`Pypurs.Build.CacheWire.ExprType`](../../src/Pypurs/Build/CacheWire/ExprType.purs) | Interned `ExprType` DAG binary encoder and decoder for native cache files. |
| [`Pypurs.Build.CacheWire.Primitives`](../../src/Pypurs/Build/CacheWire/Primitives.purs) | Primitive binary wire combinators shared across native cache serializers. |
| [`Pypurs.Build.CacheWire.Syntax`](../../src/Pypurs/Build/CacheWire/Syntax.purs) | Binary wire codec for `NeutralExpr` trees used by the native module cache. |
| [`Pypurs.Build.CacheWire.SyntaxOps`](../../src/Pypurs/Build/CacheWire/SyntaxOps.purs) | Binary wire codecs for PBO accessors, primitive operators, literals, effects, and binders. |
| [`Pypurs.Build.CoreFnInputs`](../../src/Pypurs/Build/CoreFnInputs.purs) | Load pre-generated TAST `corefn.json` files for `--from-corefn` mode. |
| [`Pypurs.Build.FfiDiagnostics`](../../src/Pypurs/Build/FfiDiagnostics.purs) | Compile-time diagnostics for missing Python FFI files and idiomatic exports. |
| [`Pypurs.Build.FileEmission`](../../src/Pypurs/Build/FileEmission.purs) | Preserve generated JS files whose UTF-8 bytes are already up to date. |
| [`Pypurs.Build.Metrics`](../../src/Pypurs/Build/Metrics.purs) | Measure named build phases and return the measured result. |
| [`Pypurs.Build.ModuleCache`](../../src/Pypurs/Build/ModuleCache.purs) | Observation-driven persistent modular disk cache v2 with early cutoff for pypurs (identical semantics on JS and native Rust hosts). |
| [`Pypurs.Build.ModuleCache.Types`](../../src/Pypurs/Build/ModuleCache/Types.purs) | Shared types and helpers for the observation-driven modular cache v2. |
| [`Pypurs.Build.ModuleCache.Validate`](../../src/Pypurs/Build/ModuleCache/Validate.purs) | Early-cutoff candidate validation and dependency analysis for ModuleCache v2. |
| [`Pypurs.Build.Parallel`](../../src/Pypurs/Build/Parallel.purs) | Host-backed parallelism primitives (Rust threads on native, sequential on JS). |
| [`Pypurs.Build.Profile`](../../src/Pypurs/Build/Profile.purs) | Invocation-local, observational timings for `--profile-build`. |
| [`Pypurs.Build.StubCache`](../../src/Pypurs/Build/StubCache.purs) | Compact binary sidecar cache of lightweight CoreFn module stubs so warm incremental builds avoid eager `mu` materialization on backend cache hits. |
| [`Pypurs.Build.Watch`](../../src/Pypurs/Build/Watch.purs) | Foreground source-file watcher for `--watch` (works on JS and native hosts). |
