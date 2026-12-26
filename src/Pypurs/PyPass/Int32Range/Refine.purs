-- | Sound conditional interval refinement helpers for `Pypurs.PyPass.Int32Range`.
module Pypurs.PyPass.Int32Range.Refine
  ( refineCond
  , refineCmp
  , negateCmp
  ) where

import Prelude

import Data.Foldable (foldl)
import Data.Int as Int
import Data.Map as Map
import Data.Maybe (Maybe(..))
import Data.Set (Set)
import Data.Set as Set
import Pypurs.PyAst (PyBinaryOp(..), PyExpr(..), PyUnaryOp(..), identToString)
import Pypurs.PyPass.Int32Range.Facts (CondMap, CopyMap, lookupCopySource)
import Pypurs.PyPass.Int32Range.Interval
  ( Interval
  , RangeEnv
  , addHi
  , evalIntIv
  , insertSafe
  , intersect
  , lookupInt
  , subLo
  )
import PureScript.Backend.Optimizer.CoreFn (Qualified(..))

refineCond :: Boolean -> RangeEnv -> CondMap -> CopyMap -> Set String -> PyExpr -> RangeEnv
refineCond truth env conds copies intVars = case _ of
  PyVar (Qualified Nothing id_) | truth ->
    case Map.lookup (identToString id_) conds of
      Just cs -> foldl (\e c -> refineCond true e Map.empty copies intVars c) env cs
      Nothing -> env
  PyBinary PyAnd a b | truth ->
    refineCond true (refineCond true env conds copies intVars a) conds copies intVars b
  PyBinary PyOr a b | not truth ->
    refineCond false (refineCond false env conds copies intVars a) conds copies intVars b
  PyUnary PyNot inner -> refineCond (not truth) env conds copies intVars inner
  PyBinary op a b -> refineCmp (if truth then op else negateCmp op) env copies intVars a b
  _ -> env

negateCmp :: PyBinaryOp -> PyBinaryOp
negateCmp = case _ of
  PyLt -> PyGte
  PyLte -> PyGt
  PyGt -> PyLte
  PyGte -> PyLt
  PyEq -> PyNeq
  PyNeq -> PyEq
  other -> other

refineVar :: RangeEnv -> CopyMap -> String -> (Interval -> Interval) -> RangeEnv
refineVar env copies k f =
  let
    env1 = insertSafe k (f (lookupInt env k)) env
  in
    case lookupCopySource copies k of
      Just src -> insertSafe src (f (lookupInt env1 src)) env1
      Nothing -> env1

refineCmp :: PyBinaryOp -> RangeEnv -> CopyMap -> Set String -> PyExpr -> PyExpr -> RangeEnv
refineCmp op env copies intVars a b = case op of
  PyLt -> refineLtLike (-1.0) env copies intVars a b
  PyLte -> refineLtLike 0.0 env copies intVars a b
  PyGt -> refineLtLike (-1.0) env copies intVars b a
  PyGte -> refineLtLike 0.0 env copies intVars b a
  PyEq ->
    let
      ivA = evalIntIv env a
      ivB = evalIntIv env b
      env1 = case a of
        PyVar (Qualified Nothing v) | Set.member (identToString v) intVars ->
          refineVar env copies (identToString v) (\cur -> intersect cur ivB)
        _ -> env
    in
      case b of
        PyVar (Qualified Nothing v) | Set.member (identToString v) intVars ->
          refineVar env1 copies (identToString v) (\cur -> intersect cur ivA)
        _ -> env1
  PyNeq -> case a, b of
    PyVar (Qualified Nothing v), PyInt c | Set.member (identToString v) intVars ->
      refineNeqConst env copies (identToString v) (Int.toNumber c)
    PyInt c, PyVar (Qualified Nothing v) | Set.member (identToString v) intVars ->
      refineNeqConst env copies (identToString v) (Int.toNumber c)
    _, _ -> env
  _ -> env

refineLtLike :: Number -> RangeEnv -> CopyMap -> Set String -> PyExpr -> PyExpr -> RangeEnv
refineLtLike delta env copies intVars lhs rhs =
  let
    ivL = evalIntIv env lhs
    ivR = evalIntIv env rhs
    env1 = case lhs of
      PyVar (Qualified Nothing v) | Set.member (identToString v) intVars ->
        refineVar env copies (identToString v)
          (\cur -> intersect cur { lo: cur.lo, hi: addHi ivR.hi delta })
      _ -> env
  in
    case rhs of
      PyVar (Qualified Nothing v) | Set.member (identToString v) intVars ->
        refineVar env1 copies (identToString v)
          (\cur -> intersect cur { lo: subLo ivL.lo delta, hi: cur.hi })
      _ -> env1

refineNeqConst :: RangeEnv -> CopyMap -> String -> Number -> RangeEnv
refineNeqConst env copies k cn =
  refineVar env copies k \cur ->
    if cur.lo == cn then { lo: cn + 1.0, hi: cur.hi }
    else if cur.hi == cn then { lo: cur.lo, hi: cn - 1.0 }
    else cur
