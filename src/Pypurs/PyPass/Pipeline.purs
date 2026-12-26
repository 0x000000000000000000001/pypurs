-- | Pure Python AST pass pipeline (`SelfTailRec` -> `MaybeDeforest` -> `InlineLeaf` -> `Peephole` -> `FreezeLoopCaptures` -> `LoopOpt` -> `TcoRecordOpt` -> `LambdaLift` -> `RefScalarize` -> `SubscriptCse` -> `DeadLocal` -> `Int32Range` -> `FlattenDeepExpr`).
module Pypurs.PyPass.Pipeline
  ( runPyPasses
  ) where

import Pypurs.PyAst (PyModule)
import Pypurs.PyPass.DeadLocal as DeadLocal
import Pypurs.PyPass.FlattenDeepExpr as FlattenDeepExpr
import Pypurs.PyPass.FreezeLoopCaptures as FreezeLoopCaptures
import Pypurs.PyPass.InlineLeaf as InlineLeaf
import Pypurs.PyPass.Int32Range as Int32Range
import Pypurs.PyPass.LambdaLift as LambdaLift
import Pypurs.PyPass.LoopOpt as LoopOpt
import Pypurs.PyPass.MaybeDeforest as MaybeDeforest
import Pypurs.PyPass.Peephole as Peephole
import Pypurs.PyPass.RefScalarize as RefScalarize
import Pypurs.PyPass.SelfTailRec as SelfTailRec
import Pypurs.PyPass.SubscriptCse as SubscriptCse
import Pypurs.PyPass.TcoRecordOpt as TcoRecordOpt

-- | Run mandatory correctness passes (and release optimizations) over a `PyModule`.
runPyPasses :: Boolean -> PyModule -> PyModule
runPyPasses devMode mod =
  let
    tailOpt = if devMode then mod else SelfTailRec.optimizeModule mod
    deforested = if devMode then tailOpt else MaybeDeforest.deforestModule tailOpt
    inlined = if devMode then deforested else InlineLeaf.inlineModule deforested
    peep = if devMode then inlined else Peephole.optimizeModule inlined
    frozen = FreezeLoopCaptures.freezeModule peep
    loopOpt =
      if devMode then frozen else TcoRecordOpt.optimizeModule (LoopOpt.optimizeModule frozen)
    lifted = LambdaLift.liftModule loopOpt
    refs = if devMode then lifted else RefScalarize.optimizeModule lifted
    cse = if devMode then refs else SubscriptCse.optimizeModule refs
    cleaned = if devMode then cse else DeadLocal.cleanModule cse
    ranged = if devMode then cleaned else Int32Range.optimizeModule cleaned
  in
    FlattenDeepExpr.flattenModule ranged
