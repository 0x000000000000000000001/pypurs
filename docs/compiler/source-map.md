# Source map

Generated from module headers by `npm run docs:source-map` (130 modules across 11 architectural layers). Do not edit by hand; `npm run check:source-map` fails when this page is stale.

## Layers

| Layer | Namespace | Modules | Responsibility |
| --- | --- | ---: | --- |
| [CLI & Orchestration](#cli-orchestration) | `Main`, `Main.*` | 11 | CLI entry points, option parsing, workspace preparation, project scaffolding, build orchestration, watch mode, and output emission. |
| [Core Leaf Modules](#core-leaf-modules) | `Pypurs.Budget`, `Pypurs.Hash`, `Pypurs.RuntimeNames` | 3 | Shared numeric safety valves, SHA-256 content fingerprints, and canonical Python runtime helper identifiers available to every layer. |
| [Python AST](#python-ast) | `Pypurs.PyAst`, `Pypurs.PyAst.*` | 2 | Typed Python 3.12+ AST definitions, keyword escaping, and mangled identifier names. |
| [Frontend](#frontend) | `Pypurs.Frontend.*` | 12 | Embedded `mu` compiler coordination, typed-module bridging, host capabilities, and Spago workspace source resolution. |
| [Foreign Function Interface](#foreign-function-interface) | `Pypurs.Foreign.*` | 4 | Idiomatic Python FFI scanning, pure FFI shim analysis, `@pypurs_export` and `async def` wrapper generation, and companion `.py` file resolution. |
| [Whole-Program Analysis](#whole-program-analysis) | `Pypurs.Analysis.*` | 2 | Whole-program Release declaration reachability, export-demand pruning, and Python FFI reference scanning powered by `Purlog.Demand`. |
| [TAST Optimization Passes](#tast-optimization-passes) | `Pypurs.TastPass.*` | 28 | Release-mode typed-AST (`BackendModule -> BackendModule`) optimization pipeline: ThunkFusion, CountedEndoFusion, GenericDeforest, cross-module StaticSpec, and Simplify. |
| [Code Generation](#code-generation) | `Pypurs.CodeGen.*` | 22 | TAST-to-Python lowering, TCO loop synthesis, binding groups, primitive/Int32/string/array/ST intrinsics, and direct Effect/ST loops. |
| [Python AST Optimization Passes](#python-ast-optimization-passes) | `Pypurs.PyPass.*` | 23 | Post-lowering Python AST optimization pipeline: loop capture freezing, lambda lifting, self-tail-rec lowering, Maybe deforestation, TCO record ownership, scalar induction, thunk fusion, and dead-local cleanup. |
| [Printer & Runtime](#printer-runtime) | `Pypurs.Printer`, `Pypurs.Printer.*` | 3 | Typed Python 3.12+ module, bundle, literal, entrypoint, and shared zero-dependency stdlib runtime rendering. |
| [Build, Cache & Parallel Execution](#build-cache-parallel-execution) | `Pypurs.Build.*` | 20 | Content-addressed modular binary cache v3, stub cache, early cutoff validation, targeted `.pyc` invalidation, build profiling, parallel workers, and watch polling. |

## CLI & Orchestration

CLI entry points, option parsing, workspace preparation, project scaffolding, build orchestration, watch mode, and output emission.

| Module | Responsibility |
| --- | --- |
| [`Main`](../../src/Main.purs) | Main CLI driver for pypurs: embedded mu frontend (or --from-corefn), PBO optimization, modular cache v2, and typed Python 3.12+ code generation. |
| [`Main.Daemon`](../../src/Main/Daemon.purs) | Persistent Unix-socket build daemon orchestration (`pypurs daemon` and `pypurs --daemon`). |
| [`Main.Daemon.Snapshot`](../../src/Main/Daemon/Snapshot.purs) | Workspace snapshot, build key, LRU eviction, and stat matching helpers for the persistent pypurs build daemon. |
| [`Main.Generate`](../../src/Main/Generate.purs) | Parallel & incremental build driver backed by PBO's parallel builder, a DAG-aware parallel codegen/emission pool, and observation-driven disk cache v2 with eager early-cutoff publishing. |
| [`Main.Generate.Emit`](../../src/Main/Generate/Emit.purs) | Shared output emission, restoration, and PBO builder configuration helpers. |
| [`Main.Generate.Worker`](../../src/Main/Generate/Worker.purs) | Per-module DAG-aware TAST optimization, codegen, PyPass, early-cutoff publishing, and emission worker. |
| [`Main.Init`](../../src/Main/Init.purs) | `pypurs init [dir] [--force]` zero-dependency starter project scaffolder. |
| [`Main.Load`](../../src/Main/Load.purs) | Input discovery and lazy CoreFn loading for `Main` (embedded `mu` or `--from-corefn`). |
| [`Main.Options`](../../src/Main/Options.purs) | CLI option parsing, usage help, and version identity for pypurs. |
| [`Main.Selection`](../../src/Main/Selection.purs) | Select target main modules and prune CoreFn modules to their reachable PureScript-import + Python-FFI closure. |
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

Idiomatic Python FFI scanning, pure FFI shim analysis, `@pypurs_export` and `async def` wrapper generation, and companion `.py` file resolution.

| Module | Responsibility |
| --- | --- |
| [`Pypurs.Foreign.Bridge`](../../src/Pypurs/Foreign/Bridge.purs) | Synthesize Python FFI wrapper declarations from TAST ExprType and scanned `.py` metadata. |
| [`Pypurs.Foreign.PureFfi`](../../src/Pypurs/Foreign/PureFfi.purs) | Conservative syntactic analyzer for pure curried `# pypurs: raw` Python FFI wrappers (projections `def f(x): return x`, forwarding applications, and unit/empty-object shims such as `Unsafe.Coerce.unsafeCoerce` and `Partial.Unsafe._unsafePartial`), enabling `Pypurs.TastPass.Simplify` to eliminate zero-cost FFI wrappers generically without hardcoded module names. |
| [`Pypurs.Foreign.PyFiles`](../../src/Pypurs/Foreign/PyFiles.purs) | Discover and read sibling Python FFI `.py` files alongside `.purs` modules. |
| [`Pypurs.Foreign.Scan`](../../src/Pypurs/Foreign/Scan.purs) | Scan idiomatic Python 3.12+ FFI files for top-level defs, async defs, multi-line signatures, constants, `@pypurs_export("...")` aliases, and `# pypurs: raw` pragmas. |

## Whole-Program Analysis

Whole-program Release declaration reachability, export-demand pruning, and Python FFI reference scanning powered by `Purlog.Demand`.

| Module | Responsibility |
| --- | --- |
| [`Pypurs.Analysis.PurlogDemand`](../../src/Pypurs/Analysis/PurlogDemand.purs) | Whole-program Release declaration reachability and export-demand pruning for `pypurs`, powered by the target-independent `Purlog.Demand` solver. |
| [`Pypurs.Analysis.PurlogDemand.FfiScan`](../../src/Pypurs/Analysis/PurlogDemand/FfiScan.purs) | Conservative Python FFI cross-module reference scanner for `Purlog.Demand`. |

## TAST Optimization Passes

Release-mode typed-AST (`BackendModule -> BackendModule`) optimization pipeline: ThunkFusion, CountedEndoFusion, GenericDeforest, cross-module StaticSpec, and Simplify.

| Module | Responsibility |
| --- | --- |
| [`Pypurs.TastPass.Common.Freshen`](../../src/Pypurs/TastPass/Common/Freshen.purs) | Monotonic binder alpha-renaming (`State Int`) for `Pypurs.TastPass`. |
| [`Pypurs.TastPass.Common.Names`](../../src/Pypurs/TastPass/Common/Names.purs) | Collision-free prefixes and naming helpers for Pypurs.TastPass. |
| [`Pypurs.TastPass.Common.NeutralExpr`](../../src/Pypurs/TastPass/Common/NeutralExpr.purs) | Shared inspection and construction of typed optimizer `NeutralExpr` nodes. |
| [`Pypurs.TastPass.Common.ScalarWorker`](../../src/Pypurs/TastPass/Common/ScalarWorker.purs) | Shared scalar countdown worker emitted after a thunk or counted endomorphism chain has been proven safe. |
| [`Pypurs.TastPass.Common.Scope`](../../src/Pypurs/TastPass/Common/Scope.purs) | Shared lexical scope queries, capture-avoiding traversals, substitutions, and local-availability descents across Pypurs.TastPass. |
| [`Pypurs.TastPass.Common.ScopeWalk`](../../src/Pypurs/TastPass/Common/ScopeWalk.purs) | Direct, zero-closure, short-circuiting traversals over `BackendSyntax` for `Pypurs.TastPass.Common.Scope` and bounded AST size queries. |
| [`Pypurs.TastPass.CountedEndoFusion`](../../src/Pypurs/TastPass/CountedEndoFusion.purs) | Fuse closed iterated endofunction composition chains (e.g. Church-style builders and additive/multiplicative compositions applied to pure scalar `a -> a` callbacks across `Int`, `Number`, `String`, and `Boolean`) into guarded counted TCO loops. |
| [`Pypurs.TastPass.CountedEndoFusion.Discover`](../../src/Pypurs/TastPass/CountedEndoFusion/Discover.purs) | Producer discovery for `Pypurs.TastPass.CountedEndoFusion`: proves recursive base builders and additive/multiplicative compositions. |
| [`Pypurs.TastPass.CountedEndoFusion.Emit`](../../src/Pypurs/TastPass/CountedEndoFusion/Emit.purs) | Iteration-count polynomials, overflow bounds, and guarded TCO worker emission for `Pypurs.TastPass.CountedEndoFusion`. |
| [`Pypurs.TastPass.GenericDeforest`](../../src/Pypurs/TastPass/GenericDeforest.purs) | General deforestation of `Data.Generic.Rep` typeclass derivations (`Data.Eq.Generic.genericEq`, `Data.Ord.Generic.genericCompare`, `Data.Show.Generic.genericShow`). |
| [`Pypurs.TastPass.GenericDeforest.Eq`](../../src/Pypurs/TastPass/GenericDeforest/Eq.purs) | Deforest `Data.Eq.Generic.genericEq` into direct tag and field equality checks without intermediate representation allocations. |
| [`Pypurs.TastPass.GenericDeforest.Ord`](../../src/Pypurs/TastPass/GenericDeforest/Ord.purs) | Deforest `Data.Ord.Generic.genericCompare` into direct constructor tag and field comparisons without intermediate representation allocations. |
| [`Pypurs.TastPass.GenericDeforest.Parse`](../../src/Pypurs/TastPass/GenericDeforest/Parse.purs) | Parse `Data.Generic.Rep.Generic` dictionaries into constructor-to-rep shapes for deforestation. |
| [`Pypurs.TastPass.GenericDeforest.Show`](../../src/Pypurs/TastPass/GenericDeforest/Show.purs) | Deforest `Data.Show.Generic.genericShow` into direct constructor dispatch and string formatting without intermediate representation allocations. |
| [`Pypurs.TastPass.GenericDeforest.Support`](../../src/Pypurs/TastPass/GenericDeforest/Support.purs) | Shared types, dictionary-tree parsing, representation zipping, and dictionary hoisting for generic deforestation. |
| [`Pypurs.TastPass.Pipeline`](../../src/Pypurs/TastPass/Pipeline.purs) | Release-mode typed-AST (`BackendModule -> BackendModule`) optimization pipeline for pypurs: 1. `ThunkFusion`: fuses closed immediately forced thunk chains into TCO loops. |
| [`Pypurs.TastPass.Protocol`](../../src/Pypurs/TastPass/Protocol.purs) | Shared protocol for pypurs TAST optimization passes: pure `BackendModule` rewrites that also report any private helper names introduced. |
| [`Pypurs.TastPass.Simplify`](../../src/Pypurs/TastPass/Simplify.purs) | General bounded typed-AST (`NeutralExpr`) simplifier run after `StaticSpec`. |
| [`Pypurs.TastPass.Simplify.EtaLift`](../../src/Pypurs/TastPass/Simplify/EtaLift.purs) | Lift trailing 1-arg lambdas out of pure `Branch`/`Let` trees on top-level bindings (e.g. `StateT` / `ReaderT` / `ExceptT` functions whose arms return `\s -> ...`), exposing true function arity for uncurrying, partial-app fusion, and `Either` return unboxing. |
| [`Pypurs.TastPass.Simplify.Let`](../../src/Pypurs/TastPass/Simplify/Let.purs) | Let-binding simplification, value purity, and branch-application commuting helpers split out of `Pypurs.TastPass.Simplify`. |
| [`Pypurs.TastPass.Simplify.Predicates`](../../src/Pypurs/TastPass/Simplify/Predicates.purs) | Pure expression and usage predicates for `Pypurs.TastPass.Simplify`. |
| [`Pypurs.TastPass.Simplify.Rules`](../../src/Pypurs/TastPass/Simplify/Rules.purs) | Clean modular TAST rewrite helpers for `Pypurs.TastPass.Simplify`: 1. Pure JS FFI projection/forwarding/empty-object unfolding (`PureFfiMap`). |
| [`Pypurs.TastPass.StaticSpec`](../../src/Pypurs/TastPass/StaticSpec.purs) | Static specialization pass on `NeutralExpr` (same-module + cross-module static record dictionaries). |
| [`Pypurs.TastPass.StaticSpec.NonRecInline`](../../src/Pypurs/TastPass/StaticSpec/NonRecInline.purs) | Non-recursive call-site inlining for higher-order CPS continuations, static dictionary arguments, tiny HOFs (including `Local` callbacks), ultra-tiny helpers, and cross-module exported HOFs, plus same-module & cross-module static dictionary field projection. |
| [`Pypurs.TastPass.StaticSpec.RecAnalysis`](../../src/Pypurs/TastPass/StaticSpec/RecAnalysis.purs) | Analysis and static-argument predicates for self-recursive worker-wrapper specialization (`Pypurs.TastPass.StaticSpec.RecSpec`), supporting both curried (`Abs`/`App`) and uncurried (`UncurriedAbs`/`UncurriedApp`) functions across same-module and cross-module boundaries. |
| [`Pypurs.TastPass.StaticSpec.RecSpec`](../../src/Pypurs/TastPass/StaticSpec/RecSpec.purs) | Self-recursive static-parameter worker-wrapper specialization. |
| [`Pypurs.TastPass.StaticSpec.Support`](../../src/Pypurs/TastPass/StaticSpec/Support.purs) | Shared staged-function peeling, same-module and cross-module static record dictionary extraction, purity checks, and capture-avoiding instantiation for `Pypurs.TastPass.StaticSpec`. |
| [`Pypurs.TastPass.ThunkFusion`](../../src/Pypurs/TastPass/ThunkFusion.purs) | Fuse an immediately forced, closed thunk chain into a scalar TCO worker across `Int`, `Number` (strict per-step IEEE-754 order, no reassociation), `String`, and `Boolean`. |

## Code Generation

TAST-to-Python lowering, TCO loop synthesis, binding groups, primitive/Int32/string/array/ST intrinsics, and direct Effect/ST loops.

| Module | Responsibility |
| --- | --- |
| [`Pypurs.CodeGen.ClosedRegion`](../../src/Pypurs/CodeGen/ClosedRegion.purs) | Type-directed Closed ADT Region specialization: clones closed helper clusters using unboxed enum ints and nullable `{Nullary -> None, Data -> (f0, ...)}` layouts for scalar-returning entry expressions while keeping every public export and FFI boundary 100% boxed. |
| [`Pypurs.CodeGen.ClosedRegion.Analyze`](../../src/Pypurs/CodeGen/ClosedRegion/Analyze.purs) | Type-directed candidate discovery and closure analysis for `Pypurs.CodeGen.ClosedRegion`. |
| [`Pypurs.CodeGen.Convert`](../../src/Pypurs/CodeGen/Convert.purs) | Top-level PBO BackendModule to PyModule translator for pypurs. |
| [`Pypurs.CodeGen.Convert.Bindings`](../../src/Pypurs/CodeGen/Convert/Bindings.purs) | Top-level binding emitters (uncurried, effect-direct, lazy, and plain) for Convert. |
| [`Pypurs.CodeGen.Convert.Block`](../../src/Pypurs/CodeGen/Convert/Block.purs) | Lower PBO statement blocks, Let/LetRec, Branches, Effects, and native Python loops. |
| [`Pypurs.CodeGen.Convert.BranchExpr`](../../src/Pypurs/CodeGen/Convert/BranchExpr.purs) | Expression-position `Branch` lowering (pure inline Python ternary chains with statement-level `if`/`else` fallback when any arm emits statements). |
| [`Pypurs.CodeGen.Convert.Env`](../../src/Pypurs/CodeGen/Convert/Env.purs) | Shared CodeGen environment, constructor metadata, naming, and statement accumulator. |
| [`Pypurs.CodeGen.Convert.Expr`](../../src/Pypurs/CodeGen/Convert/Expr.purs) | Lower PBO TcoExpr expressions in expression position to Python 3.12+ AST. |
| [`Pypurs.CodeGen.Convert.Local`](../../src/Pypurs/CodeGen/Convert/Local.purs) | Local binding, Effect step, and function classification helpers for Block lowering. |
| [`Pypurs.CodeGen.Convert.Loops`](../../src/Pypurs/CodeGen/Convert/Loops.purs) | Lower Effect/ST native loop calls (`for`, `forE`, `foreach`, `foreachE`, `while`, `untilE`). |
| [`Pypurs.CodeGen.Convert.TailRec`](../../src/Pypurs/CodeGen/Convert/TailRec.purs) | Allocation-free Python `while True:` lowering for `Effect` and `ST` `tailRecM` loops (direct calls and PBO-inlined `Ref`/`while`/`untilE` skeletons). |
| [`Pypurs.CodeGen.Convert.TailRecMatch`](../../src/Pypurs/CodeGen/Convert/TailRecMatch.purs) | Structural recognizer for inlined `Effect` and `ST` `tailRecM` loops (`untilE` / `ST.while` with a `Ref` holding `Step`), covering both shared step-function calls and PBO beta-reduced step bodies. |
| [`Pypurs.CodeGen.Convert.TailRecMatch.Support`](../../src/Pypurs/CodeGen/Convert/TailRecMatch/Support.purs) | Shared AST traversal and matcher helpers for `TailRecMatch`. |
| [`Pypurs.CodeGen.Convert.Tco`](../../src/Pypurs/CodeGen/Convert/Tco.purs) | Single and mutual tail-call optimization (TCO) lowering to Python `while True:` loops. |
| [`Pypurs.CodeGen.Foreign`](../../src/Pypurs/CodeGen/Foreign.purs) | Python-specific PBO foreign evaluation semantics. |
| [`Pypurs.CodeGen.Intrinsics`](../../src/Pypurs/CodeGen/Intrinsics.purs) | General, semantics-preserving Python 3.12+ intrinsics for canonical PureScript stdlib calls. |
| [`Pypurs.CodeGen.Intrinsics.Array`](../../src/Pypurs/CodeGen/Intrinsics/Array.purs) | General, semantics-preserving Python 3.12+ intrinsics for Data.Array and Data.Array.ST. |
| [`Pypurs.CodeGen.Intrinsics.ArrayLoops`](../../src/Pypurs/CodeGen/Intrinsics/ArrayLoops.purs) | Inlined Python loop intrinsics for array maps, filters, zips, folds, and predicates. |
| [`Pypurs.CodeGen.Intrinsics.String`](../../src/Pypurs/CodeGen/Intrinsics/String.purs) | General ASCII-fast-path / UTF-16-exact string intrinsics for Data.String.CodeUnits. |
| [`Pypurs.CodeGen.Intrinsics.Traversable`](../../src/Pypurs/CodeGen/Intrinsics/Traversable.purs) | General, semantics-preserving fast-path intrinsics for `Data.Traversable.traverseArrayImpl` over Identity, associative Const monoids, and Maybe Applicatives. |
| [`Pypurs.CodeGen.Normalize`](../../src/Pypurs/CodeGen/Normalize.purs) | Normalize a TAST `NeutralExpr` before TCO analysis and Python codegen: erase `Typed` / `TypeApp` wrappers, flatten nested `Abs` and `App` spines, and expose tail-position boolean short-circuiting (`&&` / `\|\|`) as `Branch` inside recursive functions so `Tco.analyze` lowers `eq`/`all`/`any` to loops. |
| [`Pypurs.CodeGen.PrimOp`](../../src/Pypurs/CodeGen/PrimOp.purs) | Lower PBO BackendOperator primitives to exact, inline Python 3.12+ expressions. |

## Python AST Optimization Passes

Post-lowering Python AST optimization pipeline: loop capture freezing, lambda lifting, self-tail-rec lowering, Maybe deforestation, TCO record ownership, scalar induction, thunk fusion, and dead-local cleanup.

| Module | Responsibility |
| --- | --- |
| [`Pypurs.PyPass.DeadLocal`](../../src/Pypurs/PyPass/DeadLocal.purs) | Pure Python AST cleanup pass: compacts acyclic/invariant TCO tuple assignments, strips redundant trailing `continue` in `while` loops, and drops unused local pure/trivial bindings inside functions. |
| [`Pypurs.PyPass.FlattenDeepExpr`](../../src/Pypurs/PyPass/FlattenDeepExpr.purs) | Mandatory Python AST safety pass: flattens expressions whose delimiter nesting depth exceeds CPython's PEG parser safety margin (`MAXLEVEL = 200`). |
| [`Pypurs.PyPass.FreezeLoopCaptures`](../../src/Pypurs/PyPass/FreezeLoopCaptures.purs) | Pure Python AST pass that freezes loop-mutated free variables captured by `PyLambda` or `PyDef` inside `while` / `for` loops (including TCO loops), preventing Python's late-binding closure capture bug. |
| [`Pypurs.PyPass.InlineLeaf`](../../src/Pypurs/PyPass/InlineLeaf.purs) | General module-local leaf helper inliner for tiny single-expression capture-free Python functions (e.g., bounds-checked array peekers). |
| [`Pypurs.PyPass.Int32Range`](../../src/Pypurs/PyPass/Int32Range.purs) | Sound interval range analysis over Python 32-bit PureScript `Int` expressions: eliminates provably overflow-free `((x + 0x80000000) & 0xFFFFFFFF) - 0x80000000` wraps and unnecessary `int(float(a) * float(b))` conversions while preserving exact 32-bit two's-complement wrap semantics whenever overflow or IEEE-754 float64 precision loss is possible. |
| [`Pypurs.PyPass.Int32Range.Facts`](../../src/Pypurs/PyPass/Int32Range/Facts.purs) | Pure integer-variable classification, copy-equivalence tracking, and boolean-flag condition provenance helpers for `Pypurs.PyPass.Int32Range`. |
| [`Pypurs.PyPass.Int32Range.Guard`](../../src/Pypurs/PyPass/Int32Range/Guard.purs) | Guarded 32-bit integer wrap lowering and ternary-assignment CSE helpers for `Pypurs.PyPass.Int32Range`. |
| [`Pypurs.PyPass.Int32Range.Interval`](../../src/Pypurs/PyPass/Int32Range/Interval.purs) | Sound interval arithmetic helpers for `Pypurs.PyPass.Int32Range`. |
| [`Pypurs.PyPass.Int32Range.Refine`](../../src/Pypurs/PyPass/Int32Range/Refine.purs) | Sound conditional interval refinement helpers for `Pypurs.PyPass.Int32Range`. |
| [`Pypurs.PyPass.LambdaLift`](../../src/Pypurs/PyPass/LambdaLift.purs) | Pure Python AST pass that lambda-lifts deeply nested `def` declarations to module top-level so emitted Python stays well below CPython's hard MAXINDENT = 100 parser limit for arbitrarily deep monadic `do` chains. |
| [`Pypurs.PyPass.LoopOpt`](../../src/Pypurs/PyPass/LoopOpt.purs) | Pure Python AST loop optimizations: 1. ScalarInduction: closed-form affine/triangular Int32 TCO accumulators (guarded n >= 0). |
| [`Pypurs.PyPass.MaybeDeforest`](../../src/Pypurs/PyPass/MaybeDeforest.purs) | Pure Python AST pass eliminating ephemeral `Maybe` tuple allocations when immediately produced as `((1, val) if cond else (0,))` and consumed by tag match. |
| [`Pypurs.PyPass.Peephole`](../../src/Pypurs/PyPass/Peephole.purs) | General semantics-preserving Python AST peephole pass: 1. Exact IEEE-754 boolean/comparison simplifications and constant folding. |
| [`Pypurs.PyPass.Peephole.Compare`](../../src/Pypurs/PyPass/Peephole/Compare.purs) | Fuse inline 3-way `ord*Impl` comparisons (`lt if a < b else (eq if a == b else gt)`) with immediate `Ordering` tag dispatches (both `min`/`max` ternaries and statement-level 3-way `if`/`elif`/`else` chains). |
| [`Pypurs.PyPass.Peephole.TupleUnpack`](../../src/Pypurs/PyPass/Peephole/TupleUnpack.purs) | Straight-line known-tuple constant-tag propagation and non-escaping tuple temporary unpacking for Python AST blocks. |
| [`Pypurs.PyPass.Pipeline`](../../src/Pypurs/PyPass/Pipeline.purs) | Pure Python AST pass pipeline (`SelfTailRec` -> `MaybeDeforest` -> `InlineLeaf` -> `Peephole` -> `FreezeLoopCaptures` -> `LoopOpt` -> `TcoRecordOpt` -> `LambdaLift` -> `RefScalarize` -> `SubscriptCse` -> `DeadLocal` -> `Int32Range` -> `FlattenDeepExpr`). |
| [`Pypurs.PyPass.RefScalarize`](../../src/Pypurs/PyPass/RefScalarize.purs) | General, multi-type scalarization of local non-escaping `_rt.Ref(init)` allocations inside function bodies. |
| [`Pypurs.PyPass.SelfTailRec`](../../src/Pypurs/PyPass/SelfTailRec.purs) | Pure Python AST pass converting direct self-tail-recursive functions (including `Effect`/`ST` `_e` workers) into `while True:` loops. |
| [`Pypurs.PyPass.SubscriptCse`](../../src/Pypurs/PyPass/SubscriptCse.purs) | General local subscript CSE for immutable ADT/tuple field accesses inside Python functions (hoisting unconditionally evaluated `v[k]` reads reused across guards and branch bodies into fast local variables). |
| [`Pypurs.PyPass.TcoRecordOpt`](../../src/Pypurs/PyPass/TcoRecordOpt.purs) | Pure Python AST pass that scalarizes/updates uniquely owned TCO record accumulators in place after cloning the updated dict spine once on entry, preserving full caller immutability and read-before-write semantics. |
| [`Pypurs.PyPass.TcoRecordOpt.NestedState`](../../src/Pypurs/PyPass/TcoRecordOpt/NestedState.purs) | General nested `Tuple` / `Record` accumulator scalarization for TCO `while True:` functions. |
| [`Pypurs.PyPass.TcoRecordOpt.NestedState.Alias`](../../src/Pypurs/PyPass/TcoRecordOpt/NestedState/Alias.purs) | Push single-use branch temporaries (including tuple-assigned TCO jumps) directly into branch assignments so `NestedState` sees direct updates. |
| [`Pypurs.PyPass.TcoRecordOpt.WhileDict`](../../src/Pypurs/PyPass/TcoRecordOpt/WhileDict.purs) | General flat-record state scalarization for `while True:` loops (including lowered `Effect`/`ST` `tailRecM` loops). |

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
| [`Pypurs.Build.CacheWire.Directives`](../../src/Pypurs/Build/CacheWire/Directives.purs) | Binary wire codecs for PBO inline directives and `StaticDict` entries. |
| [`Pypurs.Build.CacheWire.ExprType`](../../src/Pypurs/Build/CacheWire/ExprType.purs) | Interned `ExprType` DAG binary encoder and decoder for native cache files. |
| [`Pypurs.Build.CacheWire.Primitives`](../../src/Pypurs/Build/CacheWire/Primitives.purs) | Primitive binary wire combinators shared across native cache serializers. |
| [`Pypurs.Build.CacheWire.Syntax`](../../src/Pypurs/Build/CacheWire/Syntax.purs) | Binary wire codec for `NeutralExpr` trees used by the native module cache. |
| [`Pypurs.Build.CacheWire.SyntaxOps`](../../src/Pypurs/Build/CacheWire/SyntaxOps.purs) | Binary wire codecs for PBO accessors, primitive operators, literals, effects, and binders. |
| [`Pypurs.Build.CoreFnInputs`](../../src/Pypurs/Build/CoreFnInputs.purs) | Load pre-generated TAST `corefn.json` files for `--from-corefn` mode. |
| [`Pypurs.Build.Daemon`](../../src/Pypurs/Build/Daemon.purs) | Low-level Unix-socket persistent daemon FFI bindings for pypurs. |
| [`Pypurs.Build.FfiDiagnostics`](../../src/Pypurs/Build/FfiDiagnostics.purs) | Compile-time diagnostics for missing Python FFI files and idiomatic exports. |
| [`Pypurs.Build.FileEmission`](../../src/Pypurs/Build/FileEmission.purs) | Preserve generated JS files whose UTF-8 bytes are already up to date. |
| [`Pypurs.Build.Metrics`](../../src/Pypurs/Build/Metrics.purs) | Measure named build phases and return the measured result. |
| [`Pypurs.Build.ModuleCache`](../../src/Pypurs/Build/ModuleCache.purs) | Observation-driven persistent modular disk cache v2 with early cutoff for pypurs (identical semantics on JS and native Rust hosts). |
| [`Pypurs.Build.ModuleCache.Types`](../../src/Pypurs/Build/ModuleCache/Types.purs) | Shared types and helpers for the observation-driven modular cache v2. |
| [`Pypurs.Build.ModuleCache.Validate`](../../src/Pypurs/Build/ModuleCache/Validate.purs) | Early-cutoff candidate validation and dependency analysis for ModuleCache v2. |
| [`Pypurs.Build.Parallel`](../../src/Pypurs/Build/Parallel.purs) | Host-backed parallelism primitives (Rust threads on native, sequential on JS). |
| [`Pypurs.Build.Profile`](../../src/Pypurs/Build/Profile.purs) | Invocation-local, observational timings for `--profile-build`. |
| [`Pypurs.Build.StubCache`](../../src/Pypurs/Build/StubCache.purs) | Compact binary sidecar cache (v2) of lightweight CoreFn module stubs and `Purlog.Demand` module facts so warm incremental builds avoid eager `mu` materialization on backend cache hits in both Dev and Release modes. |
| [`Pypurs.Build.Watch`](../../src/Pypurs/Build/Watch.purs) | Foreground source-file watcher for `--watch` (works on JS and native hosts). |
