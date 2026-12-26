-- | General, semantics-preserving Python 3.12+ intrinsics for canonical PureScript stdlib calls.
module Pypurs.CodeGen.Intrinsics
  ( Lowered
  , IntrinsicCallbacks
  , tryPureIntrinsic
  , tryUncurriedIntrinsic
  , tryUncurriedEffectIntrinsic
  ) where

import Prelude

import Data.Maybe (Maybe(..))
import Data.Tuple (Tuple(..))
import Pypurs.CodeGen.Convert.Env (CodegenEnv(..))
import Pypurs.CodeGen.Intrinsics.Array
  ( matchArrayPure
  , matchArrayStEffect
  , matchArrayUncurried
  , peelVar
  )
import Pypurs.CodeGen.Intrinsics.String (bindIfComplex, matchStringPure)
import Pypurs.CodeGen.Intrinsics.Traversable (emitTraverseArray)
import Pypurs.PyAst (PyBinaryOp(..), PyExpr(..), PyStmt)
import Pypurs.RuntimeNames as RN
import PureScript.Backend.Optimizer.Codegen.Tco (TcoExpr)

type Lowered = { stmts :: Array PyStmt, expr :: PyExpr, env :: CodegenEnv }

type IntrinsicCallbacks =
  { lowerExpr :: CodegenEnv -> TcoExpr -> Lowered
  , lowerMany ::
      CodegenEnv
      -> Array TcoExpr
      -> { stmts :: Array PyStmt, exprs :: Array PyExpr, env :: CodegenEnv }
  }

tryPureIntrinsic
  :: CodegenEnv -> IntrinsicCallbacks -> TcoExpr -> Array TcoExpr -> Maybe Lowered
tryPureIntrinsic env@(CodegenEnv e) cb fn args
  | e.options.devMode = Nothing
  | otherwise = case peelVar env fn of
      Just (Tuple modName fnName) -> matchPure env cb modName fnName args
      Nothing -> Nothing

tryUncurriedIntrinsic
  :: CodegenEnv -> IntrinsicCallbacks -> TcoExpr -> Array TcoExpr -> Maybe Lowered
tryUncurriedIntrinsic env@(CodegenEnv e) cb fn args
  | e.options.devMode = Nothing
  | otherwise = case peelVar env fn of
      Just (Tuple modName fnName) -> matchArrayUncurried env cb modName fnName args
      Nothing -> Nothing

tryUncurriedEffectIntrinsic
  :: CodegenEnv -> IntrinsicCallbacks -> TcoExpr -> Array TcoExpr -> Maybe Lowered
tryUncurriedEffectIntrinsic env@(CodegenEnv e) cb fn args
  | e.options.devMode = Nothing
  | otherwise = case peelVar env fn of
      Just (Tuple modName fnName) -> matchArrayStEffect env cb modName fnName args
      Nothing -> Nothing

matchPure
  :: CodegenEnv -> IntrinsicCallbacks -> String -> String -> Array TcoExpr -> Maybe Lowered
matchPure env cb modName fnName args = case modName, fnName, args of
  "Data.Show", "showIntImpl", [ x ] ->
    Just (let rx = cb.lowerExpr env x in rx { expr = PyCall (PyRaw "str") [ rx.expr ] })
  "Data.Enum", "toCharCode", [ c ] ->
    Just (let rc = cb.lowerExpr env c in rc { expr = PyCall (PyRaw "ord") [ rc.expr ] })
  "Control.Monad.ST.Internal", "run", [ eff ] ->
    Just (let re = cb.lowerExpr env eff in re { expr = PyCall re.expr [] })
  "Data.Number", "pow", [ n, p ] ->
    let
      rn = cb.lowerExpr env n
      rp = cb.lowerExpr rn.env p
    in
      Just
        { stmts: rn.stmts <> rp.stmts
        , expr: PyRuntimeCall RN.numPowHelper [ rn.expr, rp.expr ]
        , env: rp.env
        }
  "Data.Ord", "ordBooleanImpl", [ lt, eq_, gt, a, b ] -> Just (emitOrdImpl env cb lt eq_ gt a b)
  "Data.Ord", "ordCharImpl", [ lt, eq_, gt, a, b ] -> Just (emitOrdImpl env cb lt eq_ gt a b)
  "Data.Ord", "ordIntImpl", [ lt, eq_, gt, a, b ] -> Just (emitOrdImpl env cb lt eq_ gt a b)
  "Data.Ord", "ordNumberImpl", [ lt, eq_, gt, a, b ] -> Just (emitOrdImpl env cb lt eq_ gt a b)
  "Data.Ord", "ordStringImpl", [ lt, eq_, gt, a, b ] -> Just (emitOrdImpl env cb lt eq_ gt a b)
  "Data.Traversable", "traverseArrayImpl", [ appFn, mapFn, pureFn, f, xs ] ->
    emitTraverseArray env cb appFn mapFn pureFn f xs
  _, _, _ -> case matchStringPure env cb.lowerExpr modName fnName args of
    Just r -> Just r
    Nothing -> matchArrayPure env cb modName fnName args

emitOrdImpl
  :: CodegenEnv
  -> IntrinsicCallbacks
  -> TcoExpr
  -> TcoExpr
  -> TcoExpr
  -> TcoExpr
  -> TcoExpr
  -> Lowered
emitOrdImpl env cb ltE eqE gtE aE bE =
  let
    rLt = cb.lowerExpr env ltE
    rEq = cb.lowerExpr rLt.env eqE
    rGt = cb.lowerExpr rEq.env gtE
    rA = cb.lowerExpr rGt.env aE
    rB = cb.lowerExpr rA.env bE
    Tuple av env1 = bindIfComplex "oa" rA.expr rB.env
    Tuple bv env2 = bindIfComplex "ob" rB.expr env1
  in
    { stmts: rLt.stmts <> rEq.stmts <> rGt.stmts <> rA.stmts <> rB.stmts <> av.stmts <> bv.stmts
    , expr: PyTernary (PyBinary PyLt av.expr bv.expr) rLt.expr
        (PyTernary (PyBinary PyEq av.expr bv.expr) rEq.expr rGt.expr)
    , env: env2
    }
