-- | Lower PBO BackendOperator primitives to exact Python 3.12+ expressions.
module Pypurs.CodeGen.PrimOp
  ( codegenPrimOp
  ) where

import Prelude

import Data.Maybe (Maybe(..))
import Pypurs.PyAst (PyBinaryOp(..), PyExpr(..), PyIdent(..), PyUnaryOp(..))
import Pypurs.RuntimeNames as RN
import PureScript.Backend.Optimizer.CoreFn (ModuleName, Qualified(..))
import PureScript.Backend.Optimizer.Syntax
  ( BackendOperator(..)
  , BackendOperator1(..)
  , BackendOperator2(..)
  , BackendOperatorNum(..)
  , BackendOperatorOrd(..)
  )

codegenPrimOp :: ModuleName -> BackendOperator PyExpr -> PyExpr
codegenPrimOp currentMod = case _ of
  Op1 op a -> codegenOp1 currentMod op a
  Op2 op a b -> codegenOp2 op a b

codegenOp1 :: ModuleName -> BackendOperator1 -> PyExpr -> PyExpr
codegenOp1 currentMod op a = case op of
  OpBooleanNot -> PyUnary PyNot a
  OpIntBitNot -> PyRuntimeCall RN.intComplementHelper [ a ]
  OpIntNegate -> PyRuntimeCall RN.i32Helper [ PyUnary PyNeg a ]
  OpNumberNegate -> PyUnary PyNeg a
  OpArrayLength -> PyCall (PyRaw "len") [ a ]
  OpIsTag (Qualified mbMod ctorIdent) ->
    let
      qMod = case mbMod of
        Just mn | mn == currentMod -> Nothing
        other -> other
    in
      PyTypeIs a (Qualified qMod (PyCtorIdent ctorIdent))

codegenOp2 :: BackendOperator2 -> PyExpr -> PyExpr -> PyExpr
codegenOp2 op a b = case op of
  OpArrayIndex -> PyIndex a b
  OpBooleanAnd -> PyBinary PyAnd a b
  OpBooleanOr -> PyBinary PyOr a b
  OpBooleanOrd ordOp -> PyBinary (ordToPyOp ordOp) a b
  OpCharOrd ordOp -> PyBinary (ordToPyOp ordOp) a b
  OpIntBitAnd -> PyRuntimeCall RN.i32Helper [ PyBinary PyBitAnd a b ]
  OpIntBitOr -> PyRuntimeCall RN.i32Helper [ PyBinary PyBitOr a b ]
  OpIntBitShiftLeft -> PyRuntimeCall RN.intShlHelper [ a, b ]
  OpIntBitShiftRight -> PyRuntimeCall RN.intShrHelper [ a, b ]
  OpIntBitXor -> PyRuntimeCall RN.i32Helper [ PyBinary PyBitXor a b ]
  OpIntBitZeroFillShiftRight -> PyRuntimeCall RN.intZshrHelper [ a, b ]
  OpIntNum numOp -> codegenIntNum numOp a b
  OpIntOrd ordOp -> PyBinary (ordToPyOp ordOp) a b
  OpNumberNum numOp -> codegenNumberNum numOp a b
  OpNumberOrd ordOp -> PyBinary (ordToPyOp ordOp) a b
  OpStringAppend -> PyBinary PyAdd a b
  OpStringOrd ordOp -> PyBinary (ordToPyOp ordOp) a b

codegenIntNum :: BackendOperatorNum -> PyExpr -> PyExpr -> PyExpr
codegenIntNum op a b = case op of
  OpAdd -> PyRuntimeCall RN.i32Helper [ PyBinary PyAdd a b ]
  OpSubtract -> PyRuntimeCall RN.i32Helper [ PyBinary PySub a b ]
  OpMultiply -> PyRuntimeCall RN.i32Helper [ PyBinary PyMul a b ]
  OpDivide -> PyRuntimeCall RN.intDivHelper [ a, b ]
  OpMod -> PyRuntimeCall RN.intModHelper [ a, b ]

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
