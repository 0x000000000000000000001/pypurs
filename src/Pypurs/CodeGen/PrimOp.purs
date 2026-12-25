-- | Lower PBO BackendOperator primitives to exact, inline Python 3.12+ expressions.
module Pypurs.CodeGen.PrimOp
  ( codegenPrimOp
  , inlineI32
  ) where

import Prelude

import Data.Int.Bits ((.&.))
import Data.Map (Map)
import Data.Map as Map
import Data.Maybe (Maybe(..))
import Pypurs.CodeGen.Convert.Env (CtorMetaMap, RegionCtor(..))
import Pypurs.PyAst (PyBinaryOp(..), PyExpr(..), PyUnaryOp(..))
import Pypurs.RuntimeNames as RN
import PureScript.Backend.Optimizer.CoreFn (Ident, ModuleName, Qualified(..))
import PureScript.Backend.Optimizer.Syntax
  ( BackendOperator(..)
  , BackendOperator1(..)
  , BackendOperator2(..)
  , BackendOperatorNum(..)
  , BackendOperatorOrd(..)
  )

mask32 :: PyExpr
mask32 = PyRaw "0xFFFFFFFF"

bias32 :: PyExpr
bias32 = PyRaw "0x80000000"

-- | Exact inline 32-bit two's-complement wrap without Python function call overhead.
inlineI32 :: PyExpr -> PyExpr
inlineI32 x = PyBinary PySub (PyBinary PyBitAnd (PyBinary PyAdd x bias32) mask32) bias32

-- | Unwrap an outer `inlineI32` when feeding into another mod-2^32 ring op (`+`, `-`, unary `-`).
stripI32 :: PyExpr -> PyExpr
stripI32 = case _ of
  PyBinary PySub
    (PyBinary PyBitAnd (PyBinary PyAdd inner (PyRaw "0x80000000")) (PyRaw "0xFFFFFFFF"))
    (PyRaw "0x80000000") -> inner
  other -> other

-- | Maximum |k| where `k * x` is exact in IEEE-754 float64 for every signed 32-bit `x` (2^53 / 2^31).
maxExactMulConst :: Int
maxExactMulConst = 4194304

isSmallMulConst :: PyExpr -> Boolean
isSmallMulConst expr = case smallAbsBound expr of
  Just b -> b <= maxExactMulConst
  Nothing -> false

-- | Conservative upper bound on |expr| when provably small (for exact float64 multiplication).
smallAbsBound :: PyExpr -> Maybe Int
smallAbsBound = case _ of
  PyInt k ->
    if k == (-2147483648) then Nothing
    else Just (if k < 0 then negate k else k)
  PyBinary PySub
    (PyBinary PyBitAnd (PyBinary PyAdd inner (PyRaw "0x80000000")) (PyRaw "0xFFFFFFFF"))
    (PyRaw "0x80000000") -> smallAbsBound inner
  PyBinary PyMod _ (PyInt k) | k > 0 -> Just (k - 1)
  PyBinary PyBitAnd _ (PyInt k) | k >= 0 -> Just k
  PyBinary PyBitAnd (PyInt k) _ | k >= 0 -> Just k
  PyBinary PyAdd a b -> do
    ba <- smallAbsBound a
    bb <- smallAbsBound b
    if ba <= 2000000 && bb <= 2000000 then Just (ba + bb) else Nothing
  PyBinary PySub a b -> do
    ba <- smallAbsBound a
    bb <- smallAbsBound b
    if ba <= 2000000 && bb <= 2000000 then Just (ba + bb) else Nothing
  _ -> Nothing

codegenPrimOp
  :: ModuleName
  -> CtorMetaMap
  -> Map (Qualified Ident) RegionCtor
  -> BackendOperator PyExpr
  -> PyExpr
codegenPrimOp currentMod ctorMeta activeRegion = case _ of
  Op1 op a -> codegenOp1 currentMod ctorMeta activeRegion op a
  Op2 op a b -> codegenOp2 op a b

codegenOp1
  :: ModuleName
  -> CtorMetaMap
  -> Map (Qualified Ident) RegionCtor
  -> BackendOperator1
  -> PyExpr
  -> PyExpr
codegenOp1 currentMod ctorMeta activeRegion op a = case op of
  OpBooleanNot -> PyUnary PyNot a
  OpIntBitNot -> PyUnary PyBitNot a
  OpIntNegate -> inlineI32 (PyUnary PyNeg (stripI32 a))
  OpNumberNegate -> PyUnary PyNeg a
  OpArrayLength -> PyCall (PyRaw "len") [ a ]
  OpIsTag (Qualified mbMod ctorIdent) ->
    let
      fullQual = case mbMod of
        Nothing -> Qualified (Just currentMod) ctorIdent
        Just mn -> Qualified (Just mn) ctorIdent
    in
      case Map.lookup fullQual activeRegion of
        Just (RegionEnum tag) -> PyBinary PyEq a (PyInt tag)
        Just RegionNullary -> PyBinary PyIs a PyNone
        Just RegionData -> PyBinary PyIsNot a PyNone
        Nothing -> case Map.lookup fullQual ctorMeta of
          Just info ->
            if info.size == 1 then PyBool true
            else if info.isEnum then PyBinary PyEq a (PyInt info.tag)
            else PyBinary PyEq (PyIndex a (PyInt 0)) (PyInt info.tag)
          Nothing -> PyBool false

codegenOp2 :: BackendOperator2 -> PyExpr -> PyExpr -> PyExpr
codegenOp2 op a b = case op of
  OpArrayIndex -> PyIndex a b
  OpBooleanAnd -> PyBinary PyAnd a b
  OpBooleanOr -> PyBinary PyOr a b
  OpBooleanOrd ordOp -> PyBinary (ordToPyOp ordOp) a b
  OpCharOrd ordOp -> PyBinary (ordToPyOp ordOp) a b
  -- Bitwise ops on signed 32-bit Python ints remain in [-2^31, 2^31 - 1] natively.
  OpIntBitAnd -> PyBinary PyBitAnd a b
  OpIntBitOr -> PyBinary PyBitOr a b
  OpIntBitXor -> PyBinary PyBitXor a b
  OpIntBitShiftLeft -> codegenShl a b
  OpIntBitShiftRight -> codegenShr a b
  OpIntBitZeroFillShiftRight -> codegenZshr a b
  OpIntNum numOp -> codegenIntNum numOp a b
  OpIntOrd ordOp -> PyBinary (ordToPyOp ordOp) a b
  OpNumberNum numOp -> codegenNumberNum numOp a b
  OpNumberOrd ordOp -> PyBinary (ordToPyOp ordOp) a b
  OpStringAppend -> PyBinary PyAdd a b
  OpStringOrd ordOp -> PyBinary (ordToPyOp ordOp) a b

codegenShl :: PyExpr -> PyExpr -> PyExpr
codegenShl a = case _ of
  PyInt k ->
    let
      s = k .&. 31
    in
      if s == 0 then a
      else inlineI32 (PyBinary PyShl a (PyInt s))
  b -> inlineI32 (PyBinary PyShl a (PyBinary PyBitAnd b (PyInt 31)))

codegenShr :: PyExpr -> PyExpr -> PyExpr
codegenShr a = case _ of
  PyInt k ->
    let
      s = k .&. 31
    in
      if s == 0 then a
      else PyBinary PyShr a (PyInt s)
  b -> PyBinary PyShr a (PyBinary PyBitAnd b (PyInt 31))

codegenZshr :: PyExpr -> PyExpr -> PyExpr
codegenZshr a = case _ of
  PyInt k ->
    let
      s = k .&. 31
    in
      if s == 0 then a
      else PyBinary PyShr (PyBinary PyBitAnd a mask32) (PyInt s)
  b -> PyRuntimeCall RN.intZshrHelper [ a, b ]

codegenIntNum :: BackendOperatorNum -> PyExpr -> PyExpr -> PyExpr
codegenIntNum op a b = case op of
  OpAdd -> inlineI32 (PyBinary PyAdd (stripI32 a) (stripI32 b))
  OpSubtract -> inlineI32 (PyBinary PySub (stripI32 a) (stripI32 b))
  OpMultiply ->
    if isSmallMulConst a || isSmallMulConst b then
      inlineI32 (PyBinary PyMul a b)
    else
      inlineI32
        ( PyCall (PyRaw "int")
            [ PyBinary PyMul (PyCall (PyRaw "float") [ a ]) (PyCall (PyRaw "float") [ b ]) ]
        )
  OpDivide -> case b of
    PyInt k | k > 0 -> PyBinary PyFloorDiv a (PyInt k)
    _ -> PyRuntimeCall RN.intDivHelper [ a, b ]
  OpMod -> case b of
    PyInt k | k > 0 -> PyBinary PyMod a (PyInt k)
    _ -> PyRuntimeCall RN.intModHelper [ a, b ]

codegenNumberNum :: BackendOperatorNum -> PyExpr -> PyExpr -> PyExpr
codegenNumberNum op a b = case op of
  OpAdd -> PyBinary PyAdd a b
  OpSubtract -> PyBinary PySub a b
  OpMultiply -> PyBinary PyMul a b
  OpDivide -> PyRuntimeCall RN.numDivHelper [ a, b ]
  OpMod -> PyRuntimeCall RN.numModHelper [ a, b ]

ordToPyOp :: BackendOperatorOrd -> PyBinaryOp
ordToPyOp = case _ of
  OpEq -> PyEq
  OpNotEq -> PyNeq
  OpLt -> PyLt
  OpLte -> PyLte
  OpGt -> PyGt
  OpGte -> PyGte
