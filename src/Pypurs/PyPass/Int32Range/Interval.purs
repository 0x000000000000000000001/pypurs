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
  , addHi
  , subLo
  , intersect
  , joinIv
  , insertSafe
  , lookupInt
  , unboundedVars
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
import Data.Number (abs, floor, infinity, isFinite, pow)
import Data.Set (Set)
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

exactDivLimit :: Number
exactDivLimit = 4503599627370496.0

i32Full :: Interval
i32Full = { lo: i32Min, hi: i32Max }

unboundedIv :: Interval
unboundedIv = { lo: negate infinity, hi: infinity }

clampLo :: Number -> Number
clampLo x = if isFinite x && abs x <= f64SafeMax then x else negate infinity

clampHi :: Number -> Number
clampHi x = if isFinite x && abs x <= f64SafeMax then x else infinity

addHi :: Number -> Number -> Number
addHi x d = if isFinite x then clampHi (x + d) else infinity

subLo :: Number -> Number -> Number
subLo x d = if isFinite x then clampLo (x - d) else negate infinity

isBoundedIv :: Interval -> Boolean
isBoundedIv iv = isFinite iv.lo && isFinite iv.hi

fitsI32 :: Interval -> Boolean
fitsI32 iv = iv.lo >= i32Min && iv.hi <= i32Max

maxAbs :: Interval -> Number
maxAbs iv = max (abs iv.lo) (abs iv.hi)

fitsExactF64Mul :: Interval -> Interval -> Boolean
fitsExactF64Mul a b = isBoundedIv a && isBoundedIv b && maxAbs a * maxAbs b <= f64SafeMax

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

unboundedVars :: RangeEnv -> Set String
unboundedVars env = Map.keys (Map.filter (not <<< fitsI32) env)

evalIntIv :: RangeEnv -> PyExpr -> Interval
evalIntIv env expr = case unwrapWrap32 expr of
  Just inner ->
    let
      iv = evalIntIv env inner
    in
      if fitsI32 iv then iv else i32Full
  Nothing -> case expr of
    PyInt k -> { lo: Int.toNumber k, hi: Int.toNumber k }
    PyRaw "-2147483648" -> { lo: i32Min, hi: i32Min }
    PyVar (Qualified Nothing id_) -> lookupInt env (identToString id_)
    PyVar _ -> i32Full
    PyIndex _ _ -> i32Full
    PyAttr _ _ -> i32Full
    PyCall (PyRaw "ord") [ _ ] -> { lo: 0.0, hi: 1114111.0 }
    PyCall (PyRaw "len") [ _ ] -> { lo: 0.0, hi: i32Max }
    PyCall (PyRaw "int")
      [ PyBinary PyMul (PyCall (PyRaw "float") [ a ]) (PyCall (PyRaw "float") [ b ]) ] ->
      mulInterval (evalIntIv env a) (evalIntIv env b)
    PyCall (PyRaw "int") _ -> unboundedIv
    PyCall _ _ -> i32Full
    PyRuntimeCall _ _ -> i32Full
    PyBinary op a b -> evalBinaryIv env op a b
    PyUnary PyNeg a -> negInterval (evalIntIv env a)
    PyUnary PyBitNot a -> subInterval (negInterval (evalIntIv env a)) { lo: 1.0, hi: 1.0 }
    PyUnary _ _ -> unboundedIv
    PyTernary _ t f -> joinIv (evalIntIv env t) (evalIntIv env f)
    _ -> unboundedIv

evalBinaryIv :: RangeEnv -> PyBinaryOp -> PyExpr -> PyExpr -> Interval
evalBinaryIv env op a b = case op of
  PyAdd -> addInterval (evalIntIv env a) (evalIntIv env b)
  PySub -> subInterval (evalIntIv env a) (evalIntIv env b)
  PyMul -> mulInterval (evalIntIv env a) (evalIntIv env b)
  PyFloorDiv -> case b of
    PyInt d | d > 0 -> divPosInterval (evalIntIv env a) (Int.toNumber d)
    _ -> unboundedIv
  PyMod -> case b of
    PyInt m | m > 0 -> { lo: 0.0, hi: Int.toNumber (m - 1) }
    _ -> unboundedIv
  PyBitAnd -> case a, b of
    _, PyInt m | m >= 0 -> { lo: 0.0, hi: Int.toNumber m }
    PyInt m, _ | m >= 0 -> { lo: 0.0, hi: Int.toNumber m }
    _, PyRaw "0xFFFFFFFF" -> { lo: 0.0, hi: 4294967295.0 }
    PyRaw "0xFFFFFFFF", _ -> { lo: 0.0, hi: 4294967295.0 }
    _, _ ->
      if fitsI32 (evalIntIv env a) && fitsI32 (evalIntIv env b) then i32Full
      else unboundedIv
  PyBitOr ->
    if fitsI32 (evalIntIv env a) && fitsI32 (evalIntIv env b) then i32Full
    else unboundedIv
  PyBitXor ->
    if fitsI32 (evalIntIv env a) && fitsI32 (evalIntIv env b) then i32Full
    else unboundedIv
  PyShl -> case b of
    PyInt s | s >= 0 && s <= 31 ->
      let
        f = pow 2.0 (Int.toNumber s)
      in
        mulInterval (evalIntIv env a) { lo: f, hi: f }
    _ -> unboundedIv
  PyShr -> case b of
    PyInt s | s >= 0 && s <= 31 ->
      divPosInterval (evalIntIv env a) (pow 2.0 (Int.toNumber s))
    _ -> unboundedIv
  _ -> unboundedIv

addInterval :: Interval -> Interval -> Interval
addInterval a b =
  { lo: if isFinite a.lo && isFinite b.lo then clampLo (a.lo + b.lo) else negate infinity
  , hi: if isFinite a.hi && isFinite b.hi then clampHi (a.hi + b.hi) else infinity
  }

subInterval :: Interval -> Interval -> Interval
subInterval a b =
  { lo: if isFinite a.lo && isFinite b.hi then clampLo (a.lo - b.hi) else negate infinity
  , hi: if isFinite a.hi && isFinite b.lo then clampHi (a.hi - b.lo) else infinity
  }

negInterval :: Interval -> Interval
negInterval a =
  { lo: if isFinite a.hi then clampLo (negate a.hi) else negate infinity
  , hi: if isFinite a.lo then clampHi (negate a.lo) else infinity
  }

mulInterval :: Interval -> Interval -> Interval
mulInterval a b
  | isBoundedIv a && isBoundedIv b =
      let
        p1 = a.lo * b.lo
        p2 = a.lo * b.hi
        p3 = a.hi * b.lo
        p4 = a.hi * b.hi
      in
        { lo: clampLo (min (min p1 p2) (min p3 p4))
        , hi: clampHi (max (max p1 p2) (max p3 p4))
        }
  | (a.lo == 0.0 && a.hi == 0.0) || (b.lo == 0.0 && b.hi == 0.0) =
      { lo: 0.0, hi: 0.0 }
  | otherwise = unboundedIv

divPosInterval :: Interval -> Number -> Interval
divPosInterval a d =
  { lo: if isFinite a.lo then clampLo (exactFloorDiv false a.lo d) else negate infinity
  , hi: if isFinite a.hi then clampHi (exactFloorDiv true a.hi d) else infinity
  }

exactFloorDiv :: Boolean -> Number -> Number -> Number
exactFloorDiv roundUp a d
  | d == 1.0 = a
  | otherwise =
      let
        q = floor (a / d)
      in
        if abs a <= exactDivLimit then
          if q * d > a then q - 1.0
          else if (q + 1.0) * d <= a then q + 1.0
          else q
        else if roundUp then q + 1.0
        else q - 1.0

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
