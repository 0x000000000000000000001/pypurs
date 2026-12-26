# `pypurs` Blitz Fix Report

- **Worktree:** `/Users/0x1/Documents/htdocs/blitz-24h/fix-pypurs`
- **Branch:** `blitz-fix/pypurs` (based on `127f46d`)
- **Date:** 2026-12-26
- **Oracle:** Official PureScript `purs` 0.15.15 + Node.js (`v24.8.0`)
- **Python Runtimes Verified:** Python 3.12 (`python3.12`) and Python 3.13 (`python3.13`), modular and single-file `--bundle`, `--dev` and `--release`

---

## 1. Executive Summary

All assigned `pypurs` correctness bugs, rebased multitype hardening fixes, sibling FFI patches, and general performance optimizations were reproduced empirically before fixing, implemented cleanly without overfitting, covered by permanent regression tests, and verified end-to-end:

1. **[P0] `RC-S1` (`floatCommonBranchAbs` unbound variable):** Fixed in `src/Pypurs/TastPass/Simplify.purs` and audited all `renameLevel` call sites across `src/Pypurs/` (including `Simplify.purs` and `Simplify/Let.purs`). Both the 10-line single-module repro and the 3-module MTL repro (`runtime-crash-081cac31`) pass identically in `--dev` and `--release` (modular and bundle).
2. **[Rebase] 15 verified multitype soundness/strictness/hygiene/range fixes + 5 differential matrices:** Cleanly ported all 15 fixes and multi-type pass generalizations (`ThunkFusion`, `CountedEndoFusion`, `ArrayLoops`, `TcoRecordOpt`, `Peephole`) plus `tests/codegen/multitype-matrix.mjs` from `blitz-24h/pypurs-multitype` (`51b04fb..a64c8ab`) onto `HEAD` (`127f46d`) with zero conflicts.
3. **[P0/P1/P2] `RC-Y1`, `RC-Y2`, `RC-Y3`, `RC-Y4`, `RC-G7`, and `Node.Process.setExitCode`:**
   - Fixed `RC-Y1` (lone UTF-16 surrogates in stdout/stderr) and `Node.Process.setExitCode` directly in `src/Pypurs/Printer/Runtime.purs` (works in both `--dev` and `--release`, modular and bundle, even with unpatched sibling packages).
   - Fixed `RC-Y2` (`Data.Number.pow`) via `_rt.num_pow` intrinsic (`src/Pypurs/CodeGen/Intrinsics.purs`, `Runtime.purs`) and `RC-Y3` (`Data.String.Common.trim` 25-char ECMAScript whitespace incl. `U+FEFF` BOM) via `str.strip(...)` intrinsic (`src/Pypurs/CodeGen/Intrinsics/String.purs`).
   - Created and empirically verified 4 apply-ready sibling FFI patches under `patches/`: `pypurs-console.patch`, `pypurs-numbers.patch`, `pypurs-strings.patch` (covers `RC-Y3` `trim` and `RC-G7` UTF-16 `split (Pattern "")`), and `pypurs-node-process.patch`.
   - Documented and verified `RC-Y4` (`div (-2147483648) (-1) == -2147483648` consistently across `--dev` and `--release`, matching signed 32-bit `Int` semantics of `gopurs`, `purust`, and `purjs --release`).
4. **[General Perf] `Data.Array.ST.Partial.peek`/`poke`, `RefScalarize`, and `Int32Range` loop-counter bounds:**
   - Hardened `Data.Array.ST.Partial.peek`/`poke` direct indexing (both `peekImpl`/`pokeImpl` and direct `App` forms, plus argument evaluation-order binding when sub-expressions emit statements) across all 7 types (`Int`, `Number`, `String`, `Boolean`, `Record`, ADT, `newtype`) and aliasing.
   - Added general, multi-type `Pypurs.PyPass.RefScalarize` to scalarize local non-escaping `_rt.Ref(init)` allocations across all types while preserving `_rt.Ref` on escaping, aliased, and closure-captured refs (eliminated 54 of 66 `_rt.Ref` allocations in `purs-deflate`).
   - Enhanced `Pypurs.PyPass.Int32Range` (`Facts.purs`, `Refine.purs`, `Guard.purs`) with ternary conditional refinement, symmetric comparison bounds, copy-equivalence propagation, boolean-flag condition provenance (`if ... _wcond = False ... if not _wcond: break`), and exact unwrapped-arithmetic propagation, eliding redundant 32-bit wraps on provably bounded loop counters (`mLenRef = (ml + 1)`, `stepsRef = (steps + 1)`) while preserving full 32-bit wraparound soundness.
5. **[P0/P1 Soundness] `Pypurs.PyPass.Int32Range` hardening (adversarial review follow-up):**
   - Fixed [P0] `Int32Range.optIfStmt` discarding post-then/post-else flow assignments when the opposite branch always exits (`optStmtsFlow` now threads post-branch `FlowState` so `tRes.flow` / `fRes.flow` is preserved when `fExits && not tExits` or `tExits && not fExits`).
   - Fixed [P0] `wrap32` interval evaluation treating 32-bit wraparound as clamping (`intersect i32Full iv`) in both `Interval.evalIntIv` and `Int32Range.knownExprInterval`; now returns `if fitsI32 iv then iv else i32Full`.
   - Fixed [P1] unbounded-interval propagation and interval arithmetic soundness: replaced finite `±1e18` sentinel with `±infinity` (`f64SafeMax` clamping + exact floor-div), guarded `PyBitAnd`/`PyBitOr`/`PyBitXor` on `fitsI32`, seeded `dropFlowBlocks` and `updateTupleRanges` with already-non-`fitsI32` variables from `flow.ranges` (including partial overwrites and simultaneous tuple swaps), iterated `collectUnwrappedAssignedStmts` to a fixed point, tracked `0xFFFFFFFF` masks, and propagated unbounded intervals into `PyForRange` and nested `PyDef`.

---

## 2. Detailed Bug Fixes and Before/After Verification

### 2.1 `RC-S1` [P0]: `floatCommonBranchAbs` Emits Unbound Variable (`NameError`)

- **Fixture:** `purs-diff-fuzz/findings/pypurs/runtime-crash-081cac31/` (3-module MTL stack: `FuzzC2MtlDefs`, `FuzzC2MtlRun`, `Main`) and single-module distinct-binder repro.
- **Before (`127f46d`):**
  - Oracle (`purs` JS): `R:[13]:13`
  - `pypurs --dev`: `R:[13]:13`
  - `pypurs --release`: `NameError: name 'x_9' is not defined` inside `m_FuzzC2MtlRun.py` (`_v0 = ((x_9)["mul"] * 2)` inside `def _fn3(x, r, s):`).
- **Root Cause:** `floatCommonBranchAbs` in `src/Pypurs/TastPass/Simplify.purs` floated `Abs` parameters using `defArm.params`'s binder names (`Just "r"`) while renaming branch arms with `renameLevel oldL newL e`, which preserved the arm's original `Ident` (`Just "x"`). When `Freshen.freshenWithEnv` subsequently alpha-renamed the `Abs` using `Map Binder Level` (`Tuple (Maybe Ident) Level`), `(Just "x", Level 9)` failed to match `(Just "r", Level 9)` and stayed pinned to dangling `Level 9`, emitting unbound `x_9`.
- **Fix:**
  - Replaced `renameLevel` with `renameLevelWithIdent oldL newMbId newL` in `floatCommonBranchAbs` (wrapping leftover params first and folding right-to-left with `A.foldr` so shadowing in nested `Abs` is also capture-avoiding).
  - Audited every `renameLevel` call site in `src/Pypurs/` and updated the two `Let` alpha-renaming sites (`Simplify.purs` `stepApp` and `Simplify/Let.purs` `stepLet`) to `renameLevelWithIdent` as well.
- **Generated Code After (`m_FuzzC2MtlRun.py` `_fn3`):**
  ```python
  def _fn3(x, r, s):
      if ((x % 2) == 0):
          _v0 = ((r)["mul"] * 2)
          ...
          next_ps = ((s + int((float(x) * float(_v0)))) + (r)["bias"])
  ```
- **After:** Both 10-line single-module (`[32]`) and 3-module MTL (`R:[13]:13`) pass identically in `--dev` and `--release` (modular and bundle, Python 3.12 and 3.13).

### 2.2 Rebased 15 Multitype Audit Fixes (`51b04fb..a64c8ab` -> `127f46d`)

Ported cleanly onto `127f46d` in commits `e07efc0`, `88ba56c`, `63d40f9`, and `a26d773`:
- **Bug #1 (`Int32Range` + `LoopOpt.tryAdditiveCountLoop`):** Preserves 32-bit wraparound after hoisted additive count loops (`unboundedIv` tracking).
- **Bug #2 (`MaybeDeforest`):** Preserves side-effecting `STArray.pop()` when `Just` payload is discarded.
- **Bug #3 (`TcoRecordOpt`):** Rejects interior mutable dict aliasing (`mutatedPrefixes`).
- **Bug #4 (`ClosedRegion`):** Restricts `Op1`/`Op2` scalar checks to scalar-operand primitives, preventing `OpIsTag` from capturing external boxed ADTs.
- **Bug #5 (`Peephole.Compare.eqAtom` + `Int32Range.Guard.eqPureExpr`):** Exact signed-zero (`-0.0` vs `+0.0`) discrimination.
- **Bug #6 (`LoopOpt.tryScalarInduction`):** Guards non-atomic partial steps with `if n > 0:`.
- **Bug #7 & #10 (`SubscriptCse`):** Mutation safety across `STArray` writes, multi-arg direct ST workers, `optExprStmt`, and closures.
- **Bug #8 (`TcoRecordOpt`):** Collision-free `_ruN` temp allocation via `allocRuTemps`.
- **Bug #9 (`LoopOpt.tryThunkFusion`):** Short-circuit `&&`/`||` laziness preservation, `n > 0` guard for partial affine steps, and `_tv`/`_tk`/`_fused` hygiene.
- **Bug #11 (`InlineLeaf`):** Local parameter and binding shadowing guard (`collectDefShadowed`).
- **Bug #12 (`Peephole.simpBinary`):** Compares `PyStr` ordering by Python UCS-4 code points (`Data.String.CodePoints.toCodePointArray`) instead of host JS UTF-16 order.
- **Bug #13 (`MaybeDeforest.fuseMaybeMatch`):** Rejects expression-level heap-read substitution across calls or lambdas (`readsHeap && hasCallOrLambda`).
- **Bug #14 (`Traversable.emitConstFold` + `TcoRecordOpt`):** Strict temporary evaluation for `Const (Conj ...)` / `Const (Disj ...)`, and do-while `cond` check at loop bottom so `cond` runs once on iteration 0.
- **Bug #15 (`Int32Range.refineCmp` + `forRangeInterval`):** Preserves `cur.lo`/`cur.hi` on `unboundedIv` and removes false `i32Max - 1` clamping on `Array.range _ 2147483647`.
- **Generalizations:** Multi-type `ThunkFusion`, `CountedEndoFusion`, `ArrayLoops`, `TcoRecordOpt` (arbitrary arity `N >= 1`, leaf cap 24), plus all 5 differential test matrices in `tests/codegen/multitype-matrix.mjs`.

### 2.3 `RC-Y1` [P0]: Lone Surrogates in `Effect.Console.log` (`UnicodeEncodeError`)

- **Fixture:** `purs-diff-fuzz/findings/pypurs/runtime-crash-a3dc02f7/` (`CU.drop 1 "\x01F600"`).
- **Before:**
  - Oracle (`purs` JS): `["2|1|\"😀\"|\"\ufffd\"|\"😀\"|\"\"|[128512]|true"]` (UTF-8 `U+FFFD`, bytes `ef bf bd`).
  - `pypurs --dev` & `--release`: `UnicodeEncodeError: 'utf-8' codec can't encode character '\ude00' in position 14: surrogates not allowed`.
- **Root Cause:** Python's default UTF-8 stdout/stderr error handler raises `UnicodeEncodeError` on lone UTF-16 surrogates, while Python's built-in `errors='replace'` emits ASCII `?` (`0x3f`) instead of UTF-8 `U+FFFD` (`ef bf bd`).
- **Fix:**
  - Compiler runtime (`src/Pypurs/Printer/Runtime.purs`): Registered custom codec error handler `pypurs_utf8_replace` returning `(b'\xef\xbf\xbd' * n, err.end)` for UTF-8 streams (falling back to `b'?' * n` on non-UTF-8 encodings), and invoked `_enable_safe_stdio()` in `run_main`. Preserves binary `sys.stdout.buffer` untouched.
  - Sibling FFI patch (`patches/pypurs-console.patch`): Added `_safe_print` fallback in `pypurs-console/src/Effect/Console.py` so `Effect.Console` is safe even outside `run_main` or on non-reconfigurable streams.
- **After:** Exact byte-for-byte match with Node.js oracle (`U+FFFD`) in `--dev` and `--release`, modular and bundle, Python 3.12 and 3.13.

### 2.4 `RC-Y2` [P1]: `Data.Number.pow (-0.0) (-1.0)` Returns `NaN` Instead of `-Inf`

- **Fixture:** `purs-diff-fuzz/findings/pypurs/output-mismatch-a02cc251/`.
- **Before:** Oracle: `-Inf`; `pypurs --dev` and `--release`: `NaN`.
- **Root Cause:** Python's `math.pow(0.0, -1.0)` and `math.pow(-0.0, -1.0)` raise `ValueError: math domain error`, which `pypurs-numbers/src/Data/Number.py` caught and converted unconditionally to `math.nan`.
- **Fix:**
  - Compiler runtime + intrinsic (`src/Pypurs/RuntimeNames.purs`, `Runtime.purs`, `Printer.purs`, `CodeGen/Intrinsics.purs`, `PyPass/SubscriptCse.purs`): Added `_rt.num_pow(n, p)` implementing complete ECMAScript `Math.pow` semantics (verified 529/529 pairs against Node.js `Math.pow` across `NaN`, `+/-Inf`, `+/-0.0`, odd/even/fractional/large exponents) and lowered `Data.Number.pow` calls directly to `_rt.num_pow(n, p)`.
  - Sibling FFI patch (`patches/pypurs-numbers.patch`): Ported the identical ECMAScript `pow` implementation to `pypurs-numbers/src/Data/Number.py` so `--dev` and higher-order `Num.pow` values also match 100%.
- **Generated Code After (`m_Main.py`):** `x = _rt.num_pow((-0.0), -1.0)`.
- **After:** Matches oracle (`-Inf`) and full 10-case IEEE-754 `pow` matrix in Python 3.12 and 3.13.

### 2.5 `RC-Y3` [P2] & `RC-G7` [P2]: `Data.String.Common.trim` (U+FEFF BOM) & `split (Pattern "")`

- **Fixtures:** `output-mismatch-1e56be3f` (`SCommon.trim "\x00FEFFhi\x00FEFF"`) and `output-mismatch-141383b1` (`SCommon.split (Pattern "") "a\x01F600b"`).
- **Before:**
  - `trim`: Oracle `"hi"`, `pypurs` `"\ufeffhi\ufeff"` (Python `str.strip()` omits `U+FEFF` and over-strips `U+001C..U+001F` and `U+0085`).
  - `split (Pattern "")`: Oracle `["a","\ufffd","\ufffd","b"]` (UTF-16 code units), `pypurs` `["a","😀","b"]`.
- **Fix:**
  - Compiler intrinsic (`src/Pypurs/CodeGen/Intrinsics/String.purs`, `Printer/Literals.purs`): Lowered `Data.String.Common.trim` to `(s).strip(<25-char ECMAScript WhiteSpace + LineTerminator>)` verified across all 1,112,064 Unicode scalar values against Node.js `String.prototype.trim()`, and escaped invisible Unicode whitespace code points cleanly as `\uXXXX` in generated Python literals.
  - Sibling FFI patch (`patches/pypurs-strings.patch`): Updated `trim` to `s.strip(_ECMA_WS)` and `split("")` to match UTF-16 code units on astral strings while keeping the fast `list(s)` path for ASCII/BMP strings.
- **Generated Code After:** `("\ufeffhi\ufeff").strip("\t\n\x0b\x0c\r \u00a0\u1680\u2000...\ufeff")`.
- **After:** Both `output-mismatch-1e56be3f` and `output-mismatch-141383b1` match the oracle 100% in `--dev` and `--release`.

### 2.6 `Node.Process.setExitCode` Silently Ignored on Normal Return

- **Repro (`purs-deflate/COMPILER_BOTTLENECKS.md` Bug 3):** `main = Process.setExitCode 2`.
- **Before:** Oracle exit code `2`; `pypurs --dev` and `--release` exit code `0`.
- **Root Cause:** `pypurs-node-process` stored `_EXIT_CODE[0] = code` locally without `runtime.py`'s `run_main` consulting it at normal exit.
- **Fix:**
  - Compiler runtime (`src/Pypurs/Printer/Runtime.purs`): Added shared `_exit_code = sys.modules.setdefault('_pypurs_exit_code', [None])` and checked both `_exit_code[0]` and (for backward compatibility with unpatched `pypurs-node-process`) `sys.modules.get('_ps.f_Node__Process').getExitCodeImpl()` after `asyncio.run(_driver())` returns, exiting with `sys.exit(code)` when `code` is a non-zero `int`.
  - Sibling FFI patch (`patches/pypurs-node-process.patch`): Wired `_EXIT_CODE` directly to `sys.modules.setdefault("_pypurs_exit_code", [None])`.
- **After:** `setExitCode 2` exits with status `2` and `setExitCode 3 *> setExitCode 0` exits with status `0` across `--dev`, `--release`, modular, bundle, Python 3.12, and Python 3.13.

### 2.7 `RC-Y4` [P2]: `div (-2147483648) (-1)` Signed 32-Bit Invariant

- **Fixture:** `purs-diff-fuzz/findings/pypurs/output-mismatch-f08132af/`.
- **Behavior:** Both `pypurs --dev` (`pypurs-prelude/src/Data/EuclideanRing.py`) and `pypurs --release` (`runtime.py` `int_div`) wrap `div (-2147483648) (-1)` to `-2147483648`, enforcing PureScript's signed 32-bit `Int` range `[-2^31, 2^31 - 1]` consistently with `gopurs`, `purust`, and `purjs --release` (unlike raw JS `Data.EuclideanRing.intDiv`, which momentarily produces `2147483648`).
- **Note on constant folding:** When `div (-2147483648) (-1)` is applied to compile-time constants directly, upstream PBO (`purescript-backend-optimizer`, outside this worktree) evaluates `div` on the JS host before backend codegen. For all runtime values, `--dev` and `--release` agree 100% (`-2147483648|0`), verified by permanent regression test.

### 2.8 General Perf: `Data.Array.ST.Partial`, `RefScalarize`, and `Int32Range` Loop Bounds

- **`Data.Array.ST.Partial.peek`/`poke` (`src/Pypurs/CodeGen/Intrinsics/Array.purs`, `CodeGen/Convert/Local.purs`):**
  - Lowered both `peekImpl`/`pokeImpl` (`UncurriedEffectApp`) and direct `peek`/`poke` (`App`) to direct list indexing `(arr)[i]` / `(arr)[i] = v`, with evaluation-order binding (`bindIfComplex`) whenever argument sub-expressions emit statements.
  - Verified zero `peekImpl`/`pokeImpl` calls in `purs-deflate` and across all 7 types (`Int`, `Number`, `String`, `Boolean`, `Record`, ADT, `newtype`) plus aliased `STArray` writes.
- **`Pypurs.PyPass.RefScalarize` (`src/Pypurs/PyPass/RefScalarize.purs`, `PyPass/Pipeline.purs`):**
  - General, multi-type scalarization of local unaliased non-escaping `_rt.Ref(init)` allocations inside `PyDef` bodies (rejecting any ref captured by a lambda or nested `def`, passed as an argument, stored in a container, returned, aliased, or reassigned to a non-Ref).
  - Reduced `_rt.Ref(` allocations in `purs-deflate` from **66 -> 12** (preserving the 12 genuinely escaping refs in `BitReader`/`BitWriter` records and closures).
  - Eliminated all `_rt.Ref` and 32-bit wraps in `Codec.Deflate.Checksum.crc32Slice_u`.
- **`Pypurs.PyPass.Int32Range` (`Int32Range.purs`, `Int32Range/Facts.purs`, `Int32Range/Refine.purs`, `Int32Range/Guard.purs`):**
  - Added conditional interval refinement on `PyTernary` (`min`/`max`), symmetric `refineCmp`, copy-equivalence propagation (`ml = mLenRef`), boolean-flag condition provenance (`if ... _wcond = False ... if not _wcond: break`, supporting leading pure local-var copies), and exact unwrapped-arithmetic propagation in `collectUnwrappedAssignedStmts` (preserving Bug #1 and Bug #15 `unboundedIv` soundness).
  - Generated Python in `Codec.Deflate.Deflate.findBestMatch_e`:
    - Before: `(mLenRef).value = ((((ml + 1) + 0x80000000) & 0xFFFFFFFF) - 0x80000000)` and `(stepsRef).value = ((((steps + 1) + 0x80000000) & 0xFFFFFFFF) - 0x80000000)`
    - After: `mLenRef = (ml + 1)` and `stepsRef = (steps + 1)` (zero wrap32, zero overflow guard branch, zero `_rt.Ref` indirection).
  - `purs-deflate` `Test.Main` (215 tests, Python 3.12 median of 3): **2894.6 ms -> 2703.3 ms (-6.6%)** with bit-exact digest `5a02fc5c`.

### 2.9 `Int32Range` Soundness Fixes (Adversarial Review Follow-Up)

1. **[P0] `Int32Range.optIfStmt` post-branch flow loss (exposed by `RefScalarize`):**
   - **Before (`59e65cf`):** On an inlined `tailRecM`/`STRef` loop initializing `r <- STRef.new 0`, setting `r = 2147483647` in `if cond` while `else` returns `Done 0`, and reading `v <- STRef.read r; pure (Done (v + 1))` in the loop, `optIfStmt` returned pre-then `flowThen` (`r = [0, 0]`) instead of post-then flow, eliding `wrap32` and outputting `[2147483648, 0]` in `--release` instead of `[-2147483648, 0]` (oracle & `--dev`).
   - **Root Cause:** `optStmts` discarded the final `FlowState` after processing statements, so `optIfStmt` fell back to pre-branch `flowThen` when `else` exited.
   - **Fix (`src/Pypurs/PyPass/Int32Range.purs`):** Added `optStmtsFlow` returning `{ flow, stmts }` and updated `optIfStmt` to return `tRes.flow` when `fExits && not tExits` and `fRes.flow` when `tExits && not fExits`.
   - **After:** Generated Python scalarizes `r` cleanly AND preserves `((((v + 1) + 0x80000000) & 0xFFFFFFFF) - 0x80000000)`; both `ifExitElseMutThen`, symmetric `ifExitThenMutElse`, and underflow `ifExitElseUnderflow` match the JS oracle (`[-2147483648, 0]` and `[2147483647, 0]`) across `--dev`/`--release`, modular/bundle, and Python 3.12/3.13.

2. **[P0] `wrap32` interval clamping instead of modulo-2^32 wraparound:**
   - **Before (`59e65cf`):** Both `Interval.evalIntIv` and `Int32Range.knownExprInterval` computed `intersect i32Full iv` on `wrap32(inner)`. For `noIfWrapOverflow k = let y = 2147483640 + mod k 10 in show y <> "|" <> show (y - 5)` on `[8, 9]`, intersecting `[2147483640, 2147483649]` with `i32Full` yielded `[2147483640, 2147483647]`, omitting the wrapped tail `{-2147483648, -2147483647}` and causing `y - 5` to elide `wrap32` and emit `["-2147483648|-2147483653", "-2147483647|-2147483652"]` in `--release` (oracle & `--dev`: `["-2147483648|2147483643", "-2147483647|2147483644"]`). Symmetric underflow at `bottom` emitted `2147483653`/`2147483657`.
   - **Fix (`src/Pypurs/PyPass/Int32Range/Interval.purs`, `src/Pypurs/PyPass/Int32Range.purs`):** In `evalIntIv`, `Just inner -> let iv = evalIntIv env inner in if fitsI32 iv then iv else i32Full`; in `knownExprInterval`, `e | isWrap32 e -> Just (evalIntIv flow.ranges e)`.
   - **After:** All overflow, underflow, nested-expression, and double-wraparound cases preserve `wrap32` on downstream arithmetic and match the JS oracle 100%.

3. **[P1] Unbounded-interval propagation and interval arithmetic hardening:**
   - **Root Cause:** `unboundedIv = { lo: -1.0e18, hi: 1.0e18 }` was smaller than `Int * Int` (`4.61e18`) and could be shrunk falsely into `i32Full` by `PyShr`/`PyFloorDiv`; `PyBitOr`, `PyBitXor`, and general `PyBitAnd` returned `i32Full` even for unbounded operands; `dropFlowBlocks` and `updateTupleRanges` seeded `collectUnwrappedAssignedStmts` / `mayExceedI32Expr` with `Set.empty` instead of already-unbounded variables in `flow.ranges`; `collectUnwrappedAssignedStmts` stopped after 3 passes; and `a & 0xFFFFFFFF` assignments were not tracked as `[0, 4294967295]`.
   - **Fix (`Interval.purs`, `Refine.purs`, `Guard.purs`, `Int32Range.purs`):**
     - Replaced `unboundedIv` with `{ lo: negate infinity, hi: infinity }`, enforced exact-integer bounds (`|x| <= f64SafeMax`) via `clampLo`/`clampHi`/`addHi`/`subLo`, and added `exactFloorDiv` so `PyShr`/`PyFloorDiv`/`PyMul` never shrink `±infinity` or lose float64 precision.
     - Guarded `PyBitOr`, `PyBitXor`, and fallback `PyBitAnd` on `fitsI32` of both operands.
     - Seeded `dropFlowBlocks` and `updateTupleRanges` with `unboundedVars flow.ranges` (preserving unboundedness across branch/loop copies, partial overwrites, simultaneous tuple swaps, `PyForRange` unbounded bounds, and nested `PyDef` captures), iterated `collectUnwrappedAssignedStmts` to a true fixed point, and tracked `PyBitAnd _ (PyRaw "0xFFFFFFFF")` in `knownExprInterval` and `mayExceedI32Expr`.
   - **Verification:** Added 15 direct AST + Python 3.12/3.13 runtime soundness and precision tests in `tests/codegen/int32range-soundness.mjs` plus end-to-end oracle-verified PureScript regressions in `tests/codegen/diff-fuzz-regressions.mjs`.

---

## 3. Complete Verification Matrix

| Suite / Check | Result | Scope |
| --- | --- | --- |
| `npm run check:toolchain` | PASS | `pbo` + `mu` toolchain pins |
| `npm run format:check` | PASS | `purs-tidy` + Prettier across all files |
| `npm run check:conventions` | PASS | 127 modules, 0 errors, 0 warnings, accepted debt: none |
| `npm run check:source-map` | PASS | 127 modules across 10 layers up to date |
| `npm run check:charts` | PASS | 9 SVGs and README refs up to date |
| `npm run check:docs` (`--strict`) | PASS | 47 docs, 0 errors, 0 warnings |
| `npm run check:version-sync` | PASS | 9 files synchronized with `pypurs 1.1.0` |
| `npm run check:shell` | PASS | 4 shell scripts checked |
| `npm run check:python` | PASS | 32 files (`python3.12` + `ruff`) |
| `npm run test:golden` | PASS | 3 / 3 golden snapshots byte-for-byte |
| `npm run test:codegen` | PASS | 24 passed, 0 failed, 1 skipped (native-only daemon test) |
| `tools/test/run-passing.mjs --js --jobs 2 --mode both --all-pythons` | PASS | **322 passed, 0 failed**, 60 skipped (Python 3.12 + 3.13, modular + bundle) |
| `purs-deflate` (in `/tmp`) | PASS | `PASS=215 FAIL=0 DIGEST=5a02fc5c` (3.12+3.13, modular+bundle) + bit-exact CLI gzip/checksum/decompress + 8/8 exit codes |
| `purs-toml` (in `/tmp`) | PASS | `94/94` `Test.Main` (3.12+3.13) + `925/925` `toml-test` (`b339e2bb843d9513`) + bit-exact 37.7 KB roundtrip vs `purs` JS |
| `purs-diff-fuzz/findings/pypurs/*` (12 fixtures, in `/tmp` with patches) | 5/5 actionable FIXED | `runtime-crash-081cac31`, `runtime-crash-a3dc02f7`, `output-mismatch-a02cc251`, `output-mismatch-1e56be3f`, `output-mismatch-141383b1` all `MATCH_ORACLE` in `--dev` and `--release` |

### Remaining Non-`pypurs` / Spec-Boundary Items from `purs-diff-fuzz/findings/pypurs/`

- `compile-error-25cc4e80` (`RC-S3`): Upstream `mu` frontend `Prim.Row.Nub` solver for overlapping `Record.merge` labels (outside `pypurs` repo).
- `output-mismatch-dada1bc6` (`RC-S2`): Upstream `purescript-backend-optimizer` `0.0 - y -> negate y` IEEE-754 rewrite (outside `pypurs` repo).
- Intentional P3 JS-quirk / 32-bit `Int` boundaries (100% consistent across `--dev` and `--release`): `output-mismatch-f08132af` (`RC-Y4` `div bottom (-1) -> -2147483648`), `output-mismatch-da5a4f4f` (`RC-B2` `zshr (-x) 0`), `output-mismatch-ff4a932d` (`RC-B3` `Int.rem` `-0`), `output-mismatch-397ecde2` (`RC-B4` `Int.rem x 0 -> 0`), and `output-mismatch-de7c46a1` (`RC-B1` literal `$&`/`$$` replacement).

---

## 4. Sibling FFI Patches and Merge Notes

### Apply-Ready Sibling Patches (verified via `git apply --check`, `ruff`, `py_compile`, and end-to-end tests in `/tmp`)

1. `patches/pypurs-console.patch` -> apply to `pypurs-console` (`src/Effect/Console.py`: safe UTF-8 surrogate replacement).
2. `patches/pypurs-numbers.patch` -> apply to `pypurs-numbers` (`src/Data/Number.py`: full ECMAScript `Math.pow` parity).
3. `patches/pypurs-strings.patch` -> apply to `pypurs-strings` (`src/Data/String/Common.py`: 25-char ECMAScript `trim` + UTF-16 `split (Pattern "")`).
4. `patches/pypurs-node-process.patch` -> apply to `pypurs-node-process` (`src/Node/Process.py`: shared `_pypurs_exit_code` state with `runtime.py`).

### Merge Notes for `blitz-fix/pypurs`

- Branch `blitz-fix/pypurs` is a clean fast-forward descendant of `main` (`127f46d`) with focused, Conventional Commits-validated commits (4 rebased multitype commits + fix, patch, perf, Int32Range soundness hardening, test, and report commits).
- After merging `blitz-fix/pypurs` into `main`, rebuild `bin/pypurs-native` (`npm run build:native`) and run `tests/codegen/daemon.mjs` to exercise the native daemon lifecycle test alongside the JS host suite.
- Apply the 4 patches under `patches/*.patch` to their respective sibling `pypurs-*` repos, update `bootstrap-sources.json` pins once those repos commit, and remove `patches/` if desired after upstreaming.
