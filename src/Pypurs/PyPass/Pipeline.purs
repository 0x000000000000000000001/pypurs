-- | Pure Python AST pass pipeline (`SelfTailRec` -> `MaybeDeforest` -> `FreezeLoopCaptures` -> `LoopOpt` -> `TcoRecordOpt` -> `LambdaLift` -> `DeadLocal` -> `FlattenDeepExpr`).
module Pypurs.PyPass.Pipeline
  ( runPyPasses
  ) where

import Pypurs.PyAst (PyModule)
import Pypurs.PyPass.DeadLocal as DeadLocal
import Pypurs.PyPass.FlattenDeepExpr as FlattenDeepExpr
import Pypurs.PyPass.FreezeLoopCaptures as FreezeLoopCaptures
import Pypurs.PyPass.LambdaLift as LambdaLift
import Pypurs.PyPass.LoopOpt as LoopOpt
import Pypurs.PyPass.MaybeDeforest as MaybeDeforest
import Pypurs.PyPass.SelfTailRec as SelfTailRec
import Pypurs.PyPass.TcoRecordOpt as TcoRecordOpt

-- | Run mandatory correctness passes (and release optimizations) over a `PyModule`.
runPyPasses :: Boolean -> PyModule -> PyModule
runPyPasses devMode mod =
  let
    tailOpt = if devMode then mod else SelfTailRec.optimizeModule mod
    deforested = if devMode then tailOpt else MaybeDeforest.deforestModule tailOpt
    frozen = FreezeLoopCaptures.freezeModule deforested
    loopOpt =
      if devMode then frozen else TcoRecordOpt.optimizeModule (LoopOpt.optimizeModule frozen)
    lifted = LambdaLift.liftModule loopOpt
    cleaned = if devMode then lifted else DeadLocal.cleanModule lifted
  in
    FlattenDeepExpr.flattenModule cleaned
