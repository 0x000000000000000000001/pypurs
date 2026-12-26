-- | Guarded 32-bit integer wrap lowering and ternary-assignment CSE helpers
-- | for `Pypurs.PyPass.Int32Range`.
-- |
-- | Rewrites local assignments `x = wrap32(rhs)` into fast range-checked
-- | statements (avoiding CPython multi-digit `PyLong` allocations on the
-- | non-overflowing fast path while preserving exact 32-bit two's-complement
-- | overflow semantics for every integer), and splits repeated pure compound
-- | expressions in `x = (t if e <cmp> y else e)` so `e` is evaluated once.
module Pypurs.PyPass.Int32Range.Guard
  ( lowerAssignStmt
  , blockAlwaysExits
  , collectAssignedStmts
  , collectUnwrappedAssignedStmts
  , mayExceedI32Expr
  ) where

import Prelude

import Data.Array as Array
import Data.Foldable (any, foldl)
import Data.Maybe (Maybe(..))
import Data.Set (Set)
import Data.Set as Set
import Data.Tuple (Tuple(..))
import Pypurs.PyAst
  ( PyBinaryOp(..)
  , PyExpr(..)
  , PyIdent
  , PyStmt(..)
  , PyUnaryOp(..)
  , identToString
  )
import Pypurs.PyPass.Int32Range.Interval
  ( Interval
  , fitsI32
  , i32Max
  , i32Min
  , isWrap32
  , unwrapWrap32
  , wrap32
  )
import PureScript.Backend.Optimizer.CoreFn (Qualified(..))

i32Span :: Number
i32Span = 4294967296.0

lowerAssignStmt
  :: (PyExpr -> PyExpr)
  -> (PyExpr -> Interval)
  -> PyIdent
  -> PyExpr
  -> Array PyStmt
lowerAssignStmt optIntSub evalIv lhsId rhs =
  let
    lhs = PyVar (Qualified Nothing lhsId)
    lhsName = identToString lhsId
  in
    case splitTernaryCse lhsId lhsName rhs of
      Just { initExpr, cond, altExpr } ->
        lowerGuardedWrap optIntSub evalIv lhs initExpr
          <> [ PyIf cond [ PyAssign lhs altExpr ] [] ]
      Nothing ->
        lowerGuardedWrap optIntSub evalIv lhs rhs

lowerGuardedWrap
  :: (PyExpr -> PyExpr)
  -> (PyExpr -> Interval)
  -> PyExpr
  -> PyExpr
  -> Array PyStmt
lowerGuardedWrap optIntSub evalIv lhs rhs = case unwrapWrap32 rhs of
  Nothing -> [ PyAssign lhs rhs ]
  Just inner ->
    let
      inner' = optIntSub inner
      iv = evalIv inner'
    in
      if fitsI32 iv then [ PyAssign lhs inner' ]
      else if iv.lo >= i32Min && iv.hi <= i32Max + i32Span then
        let
          fixStmt =
            if iv.hi == i32Max + 1.0 then PyAssign lhs (PyRaw "-2147483648")
            else PyAssign lhs (PyBinary PySub lhs (PyRaw "0x100000000"))
        in
          [ PyAssign lhs inner'
          , PyIf (PyBinary PyGt lhs (PyInt 2147483647)) [ fixStmt ] []
          ]
      else if iv.hi <= i32Max && iv.lo >= i32Min - i32Span then
        let
          fixStmt =
            if iv.lo == i32Min - 1.0 then PyAssign lhs (PyInt 2147483647)
            else PyAssign lhs (PyBinary PyAdd lhs (PyRaw "0x100000000"))
        in
          [ PyAssign lhs inner'
          , PyIf (PyBinary PyLt lhs (PyRaw "-2147483648")) [ fixStmt ] []
          ]
      else
        let
          outOfRange = PyBinary PyOr
            (PyBinary PyLt lhs (PyRaw "-2147483648"))
            (PyBinary PyGt lhs (PyInt 2147483647))
        in
          [ PyAssign lhs inner'
          , PyIf outOfRange [ PyAssign lhs (wrap32 lhs) ] []
          ]

splitTernaryCse
  :: PyIdent
  -> String
  -> PyExpr
  -> Maybe { initExpr :: PyExpr, cond :: PyExpr, altExpr :: PyExpr }
splitTernaryCse lhsId lhsName = case _ of
  PyTernary (PyBinary op e other) t f
    | isCmpOp op && isPureNonAtomic e ->
        let
          lhsVar = PyVar (Qualified Nothing lhsId)
        in
          if eqPureExpr e f && not (mentionsVar lhsName other) && not (mentionsVar lhsName t) then
            Just { initExpr: e, cond: PyBinary op lhsVar other, altExpr: t }
          else if eqPureExpr e t && not (mentionsVar lhsName other) && not (mentionsVar lhsName f) then
            Just
              { initExpr: e
              , cond: negateCmpExact op lhsVar other
              , altExpr: f
              }
          else Nothing
  _ -> Nothing

negateCmpExact :: PyBinaryOp -> PyExpr -> PyExpr -> PyExpr
negateCmpExact op a b = case op of
  PyEq -> PyBinary PyNeq a b
  PyNeq -> PyBinary PyEq a b
  _ -> PyUnary PyNot (PyBinary op a b)

isCmpOp :: PyBinaryOp -> Boolean
isCmpOp = case _ of
  PyEq -> true
  PyNeq -> true
  PyLt -> true
  PyLte -> true
  PyGt -> true
  PyGte -> true
  _ -> false

isPureNonAtomic :: PyExpr -> Boolean
isPureNonAtomic e = isWrap32 e || case e of
  PyBinary op a b -> isPureOp op && isPureSub a && isPureSub b
  PyUnary PyNeg a -> isPureSub a
  PyUnary PyBitNot a -> isPureSub a
  _ -> false

isPureOp :: PyBinaryOp -> Boolean
isPureOp = case _ of
  PyAdd -> true
  PySub -> true
  PyMul -> true
  PyBitAnd -> true
  PyBitOr -> true
  PyBitXor -> true
  PyShl -> true
  PyShr -> true
  _ -> false

isPureSub :: PyExpr -> Boolean
isPureSub = case _ of
  PyInt _ -> true
  PyFloat _ -> true
  PyBool _ -> true
  PyRaw _ -> true
  PyVar _ -> true
  PyBinary op a b -> isPureOp op && isPureSub a && isPureSub b
  PyUnary PyNeg a -> isPureSub a
  PyUnary PyBitNot a -> isPureSub a
  _ -> false

eqPureExpr :: PyExpr -> PyExpr -> Boolean
eqPureExpr a b = case a, b of
  PyInt x, PyInt y -> x == y
  PyFloat x, PyFloat y -> eqFloatExact x y
  PyBool x, PyBool y -> x == y
  PyRaw x, PyRaw y -> x == y
  PyVar x, PyVar y -> x == y
  PyUnary o1 e1, PyUnary o2 e2 -> o1 == o2 && eqPureExpr e1 e2
  PyBinary o1 a1 b1, PyBinary o2 a2 b2 -> o1 == o2 && eqPureExpr a1 a2 && eqPureExpr b1 b2
  _, _ -> false

eqFloatExact :: Number -> Number -> Boolean
eqFloatExact x y = x == y && (x /= 0.0 || (1.0 / x < 0.0) == (1.0 / y < 0.0))

mentionsVar :: String -> PyExpr -> Boolean
mentionsVar name = go
  where
  go = case _ of
    PyVar (Qualified Nothing id_) -> identToString id_ == name
    PyList xs -> any go xs
    PyTuple xs -> any go xs
    PyDict ps -> any (\(Tuple _ v) -> go v) ps
    PyDictUpdate b ps -> go b || any (\(Tuple _ v) -> go v) ps
    PyAttr e _ -> go e
    PyIndex a i -> go a || go i
    PyCall f xs -> go f || any go xs
    PyRuntimeCall _ xs -> any go xs
    PyLambda ps b -> not (any (\p -> identToString p == name) ps) && go b
    PyUnary _ e -> go e
    PyBinary _ a b -> go a || go b
    PyTernary c t f -> go c || go t || go f
    PyTypeIs e _ -> go e
    _ -> false

blockAlwaysExits :: Array PyStmt -> Boolean
blockAlwaysExits stmts = case Array.last stmts of
  Just (PyReturn _) -> true
  Just PyBreak -> true
  Just (PyRaise _) -> true
  _ -> false

collectAssignedStmts :: Set String -> Array PyStmt -> Set String
collectAssignedStmts acc stmts = foldl collectAssignedStmt acc stmts

collectAssignedStmt :: Set String -> PyStmt -> Set String
collectAssignedStmt acc = case _ of
  PyAssign (PyVar (Qualified Nothing id_)) _ -> Set.insert (identToString id_) acc
  PyAssign (PyTuple xs) _ -> foldl addVar acc xs
  PyIf _ t f -> collectAssignedStmts (collectAssignedStmts acc t) f
  PyWhile _ b -> collectAssignedStmts acc b
  PyForRange v _ _ b -> collectAssignedStmts (Set.insert (identToString v) acc) b
  PyForIn v _ b -> collectAssignedStmts (Set.insert (identToString v) acc) b
  _ -> acc
  where
  addVar a = case _ of
    PyVar (Qualified Nothing id_) -> Set.insert (identToString id_) a
    _ -> a

mayExceedI32Expr :: Set String -> PyExpr -> Boolean
mayExceedI32Expr unw expr = case unwrapWrap32 expr of
  Just _ -> false
  Nothing -> case expr of
    PyVar (Qualified Nothing id_) -> Set.member (identToString id_) unw
    PyRaw "-2147483648" -> false
    PyRaw _ -> true
    PyCall (PyRaw "int") _ -> true
    PyBinary PyMod _ (PyInt m) | m > 0 -> false
    PyBinary PyBitAnd _ (PyInt m) | m >= 0 -> false
    PyBinary PyBitAnd (PyInt m) _ | m >= 0 -> false
    PyBinary PyShr (PyBinary PyBitAnd _ (PyRaw "0xFFFFFFFF")) (PyInt s)
      | s >= 1 && s <= 31 -> false
    PyBinary PyShr a (PyInt s) | s >= 0 && s <= 31 -> mayExceedI32Expr unw a
    PyBinary PyShr a (PyBinary PyBitAnd _ (PyInt m)) | m >= 0 && m <= 31 ->
      mayExceedI32Expr unw a
    PyBinary PyFloorDiv a (PyInt d) | d > 0 -> mayExceedI32Expr unw a
    PyBinary op a b | op == PyBitAnd || op == PyBitOr || op == PyBitXor ->
      mayExceedI32Expr unw a || mayExceedI32Expr unw b
    PyBinary op _ _ ->
      op == PyAdd || op == PySub || op == PyMul || op == PyShl || op == PyFloorDiv
        || op == PyShr
    PyUnary PyBitNot a -> mayExceedI32Expr unw a
    PyUnary PyNeg _ -> true
    PyTernary _ t f -> mayExceedI32Expr unw t || mayExceedI32Expr unw f
    _ -> false

-- | Collect local variables assigned a non-wrap32 expression that may exceed
-- | signed 32-bit bounds (e.g. hoisted `LoopOpt.tryAdditiveCountLoop` accumulators)
-- | or copied from such a variable, iterating to a fixed point.
collectUnwrappedAssignedStmts :: Set String -> Array PyStmt -> Set String
collectUnwrappedAssignedStmts acc0 stmts = go acc0
  where
  go cur =
    let
      next = foldl (collectUnwrappedStmt cur) cur stmts
    in
      if Set.size next == Set.size cur then cur else go next

collectUnwrappedStmt :: Set String -> Set String -> PyStmt -> Set String
collectUnwrappedStmt unw acc = case _ of
  PyAssign (PyVar (Qualified Nothing id_)) rhs ->
    if mayExceedI32Expr unw rhs then Set.insert (identToString id_) acc else acc
  PyAssign (PyTuple xs) (PyTuple ys) ->
    foldl addPair acc (Array.zip xs ys)
  PyIf _ t f ->
    foldl (collectUnwrappedStmt unw) (foldl (collectUnwrappedStmt unw) acc t) f
  PyWhile _ b -> foldl (collectUnwrappedStmt unw) acc b
  PyForRange v lo hi b ->
    let
      acc1 =
        if mayExceedI32Expr unw lo || mayExceedI32Expr unw hi then Set.insert (identToString v) acc
        else acc
    in
      foldl (collectUnwrappedStmt unw) acc1 b
  PyForIn _ _ b -> foldl (collectUnwrappedStmt unw) acc b
  _ -> acc
  where
  addPair a (Tuple lhs rhs) = case lhs of
    PyVar (Qualified Nothing id_) | mayExceedI32Expr unw rhs ->
      Set.insert (identToString id_) a
    _ -> a
