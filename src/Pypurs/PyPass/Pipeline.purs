-- | Pure Python AST pass pipeline (`FreezeLoopCaptures` -> `LambdaLift` -> future opts).
module Pypurs.PyPass.Pipeline
  ( runPyPasses
  ) where

import Pypurs.PyAst (PyModule)
import Pypurs.PyPass.FreezeLoopCaptures as FreezeLoopCaptures
import Pypurs.PyPass.LambdaLift as LambdaLift

-- | Run mandatory correctness passes (and release optimizations) over a `PyModule`.
runPyPasses :: Boolean -> PyModule -> PyModule
runPyPasses _devMode mod =
  LambdaLift.liftModule (FreezeLoopCaptures.freezeModule mod)
