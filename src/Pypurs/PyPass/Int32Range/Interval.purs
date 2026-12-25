-- | Sound interval arithmetic helpers for `Pypurs.PyPass.Int32Range`.
module Pypurs.PyPass.Int32Range.Interval
  ( Interval
  , RangeEnv
  , i32Min
  , i32Max
  , i32Full
  , unboundedIv
  , fitsI32
  , fitsExactF64Mul
  , intersect
  , joinIv
  , insertSafe
  , lookupInt
  , evalIntIv
  , unwrapWrap32
  , isWrap32
  , wrap32
  ) where

import Prelude

import Data.Int as Int
import Data.Map (Map)
import Data.Map as Map
import Data.Maybe (Maybe(..))
import Data.Number (abs, floor, pow)
import Pypurs.PyAst (PyBinaryOp(..), PyExpr(..), PyUnaryOp(..), identToString)
import PureScript.Backend.Optimizer.CoreFn (Qualified(..))

type Interval = { lo :: Number, hi :: Number }
type RangeEnv = Map String Interval

i32Min :: Number
i32Min = -2147483648.0

i32Max :: Number
i32Max = 2147483647.0

f64SafeMax :: Number
f64SafeMax = 9007199254740991.0

i32Full :: Interval
i32Full = { lo: i32Min, hi: i32Max }

unboundedIv :: Interval
unboundedIv = { lo: -1.0e18, hi: 1.0e18 }

fitsI32 :: Interval -> Boolean
fitsI32 iv = iv.lo >= i32Min && iv.hi <= i32Max

maxAbs :: Interval -> Number
maxAbs iv = max (abs iv.lo) (abs iv.hi)

fitsExactF64Mul :: Interval -> Interval -> Boolean
fitsExactF64Mul a b = maxAbs a * maxAbs b <= f64SafeMax

intersect :: Interval -> Interval -> Interval
intersect a b = { lo: max a.lo b.lo, hi: min a.hi b.hi }

joinIv :: Interval -> Interval -> Interval
joinIv a b = { lo: min a.lo b.lo, hi: max a.hi b.hi }

insertSafe :: String -> Interval -> RangeEnv -> RangeEnv
insertSafe k iv env = if iv.lo <= iv.hi then Map.insert k iv env else env

lookupInt :: RangeEnv -> String -> Interval
lookupInt env k = case Map.lookup k env of
  Just iv -> iv
  Nothing -> i32Full

evalIntIv :: RangeEnv -> PyExpr -> Interval
evalIntIv env expr = case unwrapWrap32 expr of
  Just inner -> intersect i32Full (evalIntIv env inner)
  Nothing -> case expr of
    PyInt k -> { lo: Int.toNumber k, hi: Int.toNumber k }
    PyVar (Qualified Nothing id_) -> lookupInt env (identToString id_)
    PyVar _ -> i32Full
    PyIndex _ _ -> i32Full
    PyAttr _ _ -> i32Full
    PyCall (PyRaw "ord") [ _ ] -> { lo: 0.0, hi: 1114111.0 }
    PyCall (PyRaw "len") [ _ ] -> { lo: 0.0, hi: i32Max }
    PyCall (PyRaw "int")
      [ PyBinary PyMul (PyCall (PyRaw "float") [ a ]) (PyCall (PyRaw "float") [ b ]) ] ->
      mulInterval (evalIntIv env a) (evalIntIv env b)
    PyCall _ _ -> i32Full
    PyRuntimeCall _ _ -> i32Full
    PyBinary op a b -> evalBinaryIv env op a b
    PyUnary PyNeg a ->
      let
        ia = evalIntIv env a
      in
        { lo: negate ia.hi, hi: negate ia.lo }
    PyUnary PyBitNot a ->
      let
        ia = evalIntIv env a
      in
        { lo: negate ia.hi - 1.0, hi: negate ia.lo - 1.0 }
    PyUnary _ _ -> unboundedIv
    PyTernary _ t f -> joinIv (evalIntIv env t) (evalIntIv env f)
    _ -> unboundedIv

evalBinaryIv :: RangeEnv -> PyBinaryOp -> PyExpr -> PyExpr -> Interval
evalBinaryIv env op a b = case op of
  PyAdd ->
    let
      ia = evalIntIv env a
      ib = evalIntIv env b
    in
      { lo: ia.lo + ib.lo, hi: ia.hi + ib.hi }
  PySub ->
    let
      ia = evalIntIv env a
      ib = evalIntIv env b
    in
      { lo: ia.lo - ib.hi, hi: ia.hi - ib.lo }
  PyMul -> mulInterval (evalIntIv env a) (evalIntIv env b)
  PyFloorDiv -> case b of
    PyInt d | d > 0 ->
      let
        ia = evalIntIv env a
      in
        { lo: floor (ia.lo / Int.toNumber d), hi: floor (ia.hi / Int.toNumber d) }
    _ -> unboundedIv
  PyMod -> case b of
    PyInt m | m > 0 -> { lo: 0.0, hi: Int.toNumber (m - 1) }
    _ -> unboundedIv
  PyBitAnd -> case a, b of
    _, PyInt m | m >= 0 -> { lo: 0.0, hi: Int.toNumber m }
    PyInt m, _ | m >= 0 -> { lo: 0.0, hi: Int.toNumber m }
    _, PyRaw "0xFFFFFFFF" -> { lo: 0.0, hi: 4294967295.0 }
    PyRaw "0xFFFFFFFF", _ -> { lo: 0.0, hi: 4294967295.0 }
    _, _ -> i32Full
  PyBitOr -> i32Full
  PyBitXor -> i32Full
  PyShl -> case b of
    PyInt s | s >= 0 && s <= 31 ->
      let
        f = pow 2.0 (Int.toNumber s)
      in
        mulInterval (evalIntIv env a) { lo: f, hi: f }
    _ -> unboundedIv
  PyShr -> case b of
    PyInt s | s >= 0 && s <= 31 ->
      let
        ia = evalIntIv env a
        f = pow 2.0 (Int.toNumber s)
      in
        { lo: floor (ia.lo / f), hi: floor (ia.hi / f) }
    _ -> unboundedIv
  _ -> unboundedIv

mulInterval :: Interval -> Interval -> Interval
mulInterval a b =
  let
    p1 = a.lo * b.lo
    p2 = a.lo * b.hi
    p3 = a.hi * b.lo
    p4 = a.hi * b.hi
  in
    { lo: min (min p1 p2) (min p3 p4), hi: max (max p1 p2) (max p3 p4) }

isWrap32 :: PyExpr -> Boolean
isWrap32 e = case unwrapWrap32 e of
  Just _ -> true
  Nothing -> false

unwrapWrap32 :: PyExpr -> Maybe PyExpr
unwrapWrap32 = case _ of
  PyBinary PySub
    (PyBinary PyBitAnd (PyBinary PyAdd inner (PyRaw "0x80000000")) (PyRaw "0xFFFFFFFF"))
    (PyRaw "0x80000000") -> Just inner
  _ -> Nothing

wrap32 :: PyExpr -> PyExpr
wrap32 inner =
  PyBinary PySub
    (PyBinary PyBitAnd (PyBinary PyAdd inner (PyRaw "0x80000000")) (PyRaw "0xFFFFFFFF"))
    (PyRaw "0x80000000")
