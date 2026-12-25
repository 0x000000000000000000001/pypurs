# Optimization passes (`Pypurs.PyPass.*`)

Every pass in `Pypurs.PyPass.Pipeline` is a pure `PyAst -> PyAst` transformation ([ADR-0001](../decisions/ADR-0001-passes-are-pure.md)) guarded by explicit numeric budgets ([ADR-0004](../decisions/ADR-0004-budgets-are-safety-valves.md)) and validated across multiple types in `tests/codegen/optimizations-multitype.mjs`:

1. **`FreezeLoopCaptures`:** binds Python loop-captured variables by default argument value so closures created inside `for`/`while` loops capture per-iteration bindings rather than Python's late-bound loop variable.
2. **`LambdaLift`:** lifts non-capturing local helper functions to module scope to avoid re-creating function objects on every call.
3. **`SelfTailRec`:** rewrites self-tail-recursive `Effect` and `ST` workers into flat `while True:` loops, preventing `RecursionError` and frame overhead.
4. **`MaybeDeforest`:** eliminates ephemeral `((1, val) if cond else (0,))` `Maybe` allocations that are immediately inspected by tag in the next statement.
5. **`TcoRecordOpt`:** detects uniquely owned TCO record accumulators, copies the record chain once before entering `while True:`, and performs read-before-write-safe in-place dict field updates inside the loop (zero per-iteration dict spreads, full PureScript immutability outside the loop).
6. **`LoopOpt`:**
   - `ScalarInduction`: recognizes affine and triangular Int32 counted loops (guarded `n >= 0`, strictly checking `unwrapI32Strict` so `String`/`Number` are never folded as Int32).
   - `ThunkFusion`: fuses counted nested 0-argument thunk chains across any type into a flat iterative loop (guarded `n >= 0`).
   - `tryAdditiveCountLoop`: hoists redundant per-iteration Int32 masking out of additive counted TCO loops.
7. **`DeadLocal`:** removes dead local assignments whose values are never read and have no side effects.
8. **`FlattenDeepExpr`:** mandatory correctness pass (runs in both Release and `--dev`) that hoists sub-expressions whenever delimiter nesting exceeds a safe threshold (`60`, well below CPython's hard `MAXLEVEL = 200` parser limit) while preserving left-to-right strict evaluation order, short-circuit `and`/`or`/ternary laziness, and lexical closures.
