-- | Lower Effect/ST native loop calls (`for`, `forE`, `foreach`, `foreachE`, `while`, `untilE`).
module Pypurs.CodeGen.Convert.Loops
  ( LoopCallbacks
  , tryEmitEffectLoop
  ) where

import Prelude

import Data.Array as Array
import Data.Array.NonEmpty as NonEmptyArray
import Data.Maybe (Maybe(..))
import Data.Tuple (Tuple(..))
import Pypurs.CodeGen.Convert.Env
  ( BlockMode
  , CodegenEnv
  , CodegenRefType(..)
  , ReturnMode(..)
  , effectLoopMode
  , effectMode
  , freshName
  , genFresh
  , localVar
  )
import Pypurs.PyAst (PyExpr(..), PyIdent(..), PyStmt(..), PyUnaryOp(..))
import PureScript.Backend.Optimizer.Codegen.Tco (TcoExpr(..))
import PureScript.Backend.Optimizer.CoreFn (Ident(..), ModuleName(..), Qualified(..))
import PureScript.Backend.Optimizer.Syntax (BackendSyntax(..))

type LoopCallbacks =
  { lowerExpr ::
      CodegenEnv -> TcoExpr -> { stmts :: Array PyStmt, expr :: PyExpr, env :: CodegenEnv }
  , emitBlock :: BlockMode -> CodegenEnv -> TcoExpr -> Array PyStmt
  }

tryEmitEffectLoop
  :: LoopCallbacks -> BlockMode -> CodegenEnv -> TcoExpr -> Array TcoExpr -> Maybe (Array PyStmt)
tryEmitEffectLoop cb mode env fn args = case fn of
  TcoExpr _ (Var (Qualified (Just (ModuleName modName)) (Ident fnName)))
    | (modName == "Control.Monad.ST.Internal" && fnName == "for")
        || (modName == "Effect" && fnName == "forE")
    , [ loE, hiE, bodyFn ] <- args ->
        let
          rLo = cb.lowerExpr env loE
          rHi = cb.lowerExpr rLo.env hiE
          Tuple loopVar bodyStmts = lowerLoopCallback cb rHi.env bodyFn
          forStmt = PyForRange loopVar rLo.expr rHi.expr (nonEmpty bodyStmts)
        in
          Just (emitFinal (rLo.stmts <> rHi.stmts <> [ forStmt ]) mode PyUnit)
    | (modName == "Control.Monad.ST.Internal" && fnName == "foreach")
        || (modName == "Effect" && fnName == "foreachE")
    , [ arrE, bodyFn ] <- args ->
        let
          rArr = cb.lowerExpr env arrE
          Tuple loopVar bodyStmts = lowerLoopCallback cb rArr.env bodyFn
          forStmt = PyForIn loopVar rArr.expr (nonEmpty bodyStmts)
        in
          Just (emitFinal (rArr.stmts <> [ forStmt ]) mode PyUnit)
    | (modName == "Control.Monad.ST.Internal" && fnName == "while")
        || (modName == "Effect" && fnName == "whileE")
    , [ condE, bodyE ] <- args ->
        let
          Tuple condId env1 = genFresh "wcond" env
          condStmts = cb.emitBlock (effectMode { return = AssignTo condId }) env1 condE
          bodyStmts = cb.emitBlock effectLoopMode env1 bodyE
          breakCheck = PyIf (PyUnary PyNot (localVar condId)) [ PyBreak ] []
          whileStmt = PyWhile (PyBool true) (condStmts <> [ breakCheck ] <> bodyStmts)
        in
          Just (emitFinal [ whileStmt ] mode PyUnit)
    | modName == "Effect" && fnName == "untilE"
    , [ condE ] <- args ->
        let
          rCond = cb.lowerExpr env condE
          whileStmt = PyWhile (PyUnary PyNot (PyCall rCond.expr [])) [ PyPass ]
        in
          Just (emitFinal (rCond.stmts <> [ whileStmt ]) mode PyUnit)
  _ -> Nothing

lowerLoopCallback :: LoopCallbacks -> CodegenEnv -> TcoExpr -> Tuple PyIdent (Array PyStmt)
lowerLoopCallback cb env = case _ of
  TcoExpr _ (Abs params body) | [ Tuple mbId lvl ] <- NonEmptyArray.toArray params ->
    let
      Tuple varId env1 = freshName RefStrict mbId lvl env
    in
      Tuple (PyUserIdent varId) (cb.emitBlock effectLoopMode env1 body)
  other ->
    let
      Tuple varId env1 = genFresh "item" env
      rFn = cb.lowerExpr env1 other
      callStmt = PyExprStmt (PyCall (PyCall rFn.expr [ localVar varId ]) [])
    in
      Tuple varId (rFn.stmts <> [ callStmt ])

emitFinal :: Array PyStmt -> BlockMode -> PyExpr -> Array PyStmt
emitFinal acc mode expr = case mode.return of
  Return -> Array.snoc acc (PyReturn (Just expr))
  AssignTo target -> Array.snoc acc (PyAssign (localVar target) expr)
  Discard -> Array.snoc acc (PyExprStmt expr)
  Continue -> acc <> [ PyExprStmt expr ]
  UntilBreak -> Array.snoc acc (PyIf expr [ PyBreak ] [])

nonEmpty :: Array PyStmt -> Array PyStmt
nonEmpty stmts = if Array.null stmts then [ PyPass ] else stmts
