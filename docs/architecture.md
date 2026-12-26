# Architecture overview

`pypurs` is a self-contained PureScript-to-Python 3.12+ compiler structured in 10 strict architectural layers (enforced mechanically by `npm run check:conventions`).

```text
PureScript sources (.purs) + Python FFI (.py)
  |
  v
[1] Embedded `mu` frontend (typed CoreFn / TAST in memory, zero `purs`)
  |
  v
[2] PBO (`purescript-backend-optimizer`) TAST semantics & optimization
  |
  v
[3] Modular Binary Cache v4 + StubCache + StaticDicts + Early Cutoff
  |
  v
[4] TastPass pipeline (Release):
      inlining, specialization, monad/fold/stream deforestation,
      TCO & mutual-recursion lowering, tuple/record compaction, dead bindings
  |
  v
[5] CodeGen: TAST -> typed PyAst (Tuple ADT ABI, ClosedRegion, Int32, zero-IIFE, intrinsics, TCO)
  |
  v
[6] PyPass pipeline (Release):
      FreezeLoopCaptures -> LambdaLift -> SelfTailRec -> InlineLeaf
      -> MaybeDeforest -> TcoRecordOpt -> LoopOpt -> DeadLocal
      -> Int32Range -> SubscriptCse -> Peephole -> DeadLocal
  |
  v
[7] Printer & Parallel Emitter:
      modular `output/_ps/*.py` + `output/<Main>/main.py`
      or standalone `output/<Main>/main.bundle.py`
      + targeted `__pycache__` `.pyc` invalidation
```

## Layer separation

1. **CLI & Orchestration (`Main`, `Main.*`):** option parsing, `init`, `watch`, opt-in persistent daemon (`Main.Daemon`, `Main.Daemon.Snapshot`), module selection, and top-level parallel build coordination.
2. **Core Leaf Modules (`Pypurs.Budget`, `Pypurs.Hash`, `Pypurs.RuntimeNames`):** shared numeric budgets, SHA-256 hashing, and runtime symbol names.
3. **Python AST (`Pypurs.PyAst`, `Pypurs.PyAst.*`):** pure Python 3.12+ AST types and identifier mangling.
4. **Frontend (`Pypurs.Frontend.*`):** embedded `mu` driver, Spago workspace discovery (`spago.yaml` / `spago.lock`), and dual JS/Rust host capabilities.
5. **Foreign Function Interface (`Pypurs.Foreign.*`):** idiomatic `.py` AST/signature scanning, pure-FFI metadata (`PureFfi`), `@pypurs_export`, `Effect` / `EffectFnN` / `async def` `EffectFnAff` bridging.
6. **TAST Optimization Passes (`Pypurs.TastPass.*`):** general typed-IR passes (dictionary specialization, fold/stream/monad deforestation, mutual-recursion TCO, topological tuple compaction, dead-code elimination).
7. **Code Generation (`Pypurs.CodeGen.*`):** TAST-to-`PyAst` lowering, closed-region scalar lowering, TCO loops, direct Effect/ST loops, primitive arithmetic, and stdlib intrinsics (`Data.Array`, `Data.Traversable`, `Data.String.*`, `Data.Foldable`).
8. **Python AST Passes (`Pypurs.PyPass.*`):** pure `PyAst -> PyAst` optimization passes bounded by explicit budgets ([ADR-0001](decisions/ADR-0001-passes-are-pure.md), [ADR-0004](decisions/ADR-0004-budgets-are-safety-valves.md)).
9. **Printer & Runtime (`Pypurs.Printer`, `Pypurs.Printer.*`):** deterministic Python 3.12+ printing and zero-dependency stdlib runtime synthesis.
10. **Build, Cache & Parallel Execution (`Pypurs.Build.*`):** binary cache v4, stub cache, cross-module static dictionaries, persistent Unix-socket daemon FFI (`Pypurs.Build.Daemon`), build profiling, file emission, and parallel workers.

For module-by-module documentation, see the auto-generated [Source map](compiler/source-map.md) and the [Compiler deep dive](compiler.md).
