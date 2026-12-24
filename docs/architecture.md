# Architecture overview

`pypurs` is a self-contained PureScript-to-Python 3.12+ compiler structured in 9 strict architectural layers (enforced mechanically by `npm run check:conventions`).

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
[3] Modular Binary Cache v3 + StubCache + Early Cutoff
  |
  v
[4] CodeGen: TAST -> typed PyAst (Tuple ADT ABI, Int32, zero-IIFE, intrinsics, TCO)
  |
  v
[5] PyPass pipeline (Release):
      FreezeLoopCaptures -> LambdaLift -> SelfTailRec
      -> MaybeDeforest -> TcoRecordOpt -> LoopOpt -> DeadLocal
  |
  v
[6] Printer & Emitter:
      modular `output/_ps/*.py` + `output/<Main>/main.py`
      or standalone `output/<Main>/main.bundle.py`
      + targeted `__pycache__` `.pyc` invalidation
```

## Layer separation

1. **CLI & Orchestration (`Main`, `Main.*`):** option parsing, `init`, `watch`, module selection, and top-level build coordination.
2. **Core Leaf Modules (`Pypurs.Budget`, `Pypurs.Hash`, `Pypurs.RuntimeNames`):** shared numeric budgets, SHA-256 hashing, and runtime symbol names.
3. **Python AST (`Pypurs.PyAst`, `Pypurs.PyAst.*`):** pure Python 3.12+ AST types and identifier mangling.
4. **Frontend (`Pypurs.Frontend.*`):** embedded `mu` driver, Spago workspace discovery (`spago.yaml` / `spago.lock`), and dual JS/Rust host capabilities.
5. **Foreign Function Interface (`Pypurs.Foreign.*`):** idiomatic `.py` AST/signature scanning, `@pypurs_export`, `Effect` / `EffectFnN` / `async def` `EffectFnAff` bridging.
6. **Code Generation (`Pypurs.CodeGen.*`):** TAST-to-`PyAst` lowering, TCO loops, direct Effect/ST loops, primitive arithmetic, and stdlib intrinsics.
7. **Python AST Passes (`Pypurs.PyPass.*`):** pure `PyAst -> PyAst` optimization passes bounded by explicit budgets ([ADR-0001](decisions/ADR-0001-passes-are-pure.md), [ADR-0004](decisions/ADR-0004-budgets-are-safety-valves.md)).
8. **Printer & Runtime (`Pypurs.Printer`, `Pypurs.Printer.*`):** deterministic Python 3.12+ printing and zero-dependency stdlib runtime synthesis.
9. **Build, Cache & Parallel Execution (`Pypurs.Build.*`):** binary cache v3, stub cache, build profiling, file emission, and parallel workers.

For module-by-module documentation, see the auto-generated [Source map](compiler/source-map.md) and the [Compiler deep dive](compiler.md).
