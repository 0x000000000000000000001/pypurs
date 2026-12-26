-- | Sound interval range analysis over Python 32-bit PureScript `Int`
-- | expressions: eliminates provably overflow-free `((x + 0x80000000) &
-- | 0xFFFFFFFF) - 0x80000000` wraps and unnecessary `int(float(a) * float(b))`
-- | conversions while preserving exact 32-bit two's-complement wrap semantics
-- | whenever overflow or IEEE-754 float64 precision loss is possible.
module Pypurs.PyPass.Int32Range
  ( optimizeModule
  ) where

import Prelude

import Data.Array as Array
import Data.Foldable (foldl)
import Data.Int as Int
import Data.Map as Map
import Data.Maybe (Maybe(..))
import Data.Set (Set)
import Data.Set as Set
import Data.Tuple (Tuple(..))
import Pypurs.PyAst
  ( PyBinaryOp(..)
  , PyExpr(..)
  , PyIdent
  , PyModule
  , PyStmt(..)
  , PyUnaryOp(..)
  , identToString
  )
import Pypurs.PyPass.Int32Range.Facts
  ( CondMap
  , CopyMap
  , collectIntVarsStmts
  , dropCondsFor
  , dropCopyFor
  , extractIfCondFlag
  , recordAssignCond
  , recordCopy
  )
import Pypurs.PyPass.Int32Range.Guard
  ( blockAlwaysExits
  , collectAssignedStmts
  , collectUnwrappedAssignedStmts
  , isGuaranteedI32Rhs
  , lowerAssignStmt
  )
import Pypurs.PyPass.Int32Range.Interval
  ( Interval
  , RangeEnv
  , evalIntIv
  , fitsExactF64Mul
  , fitsI32
  , i32Full
  , i32Max
  , insertSafe
  , intersect
  , isWrap32
  , joinIv
  , lookupInt
  , unboundedIv
  , unwrapWrap32
  , wrap32
  )
import Pypurs.PyPass.Int32Range.Refine (refineCond)
import PureScript.Backend.Optimizer.CoreFn (Qualified(..))

type FlowState =
  { ranges :: RangeEnv
  , conds :: CondMap
  , copies :: CopyMap
  }

emptyFlow :: FlowState
emptyFlow = { ranges: Map.empty, conds: Map.empty, copies: Map.empty }

optimizeModule :: PyModule -> PyModule
optimizeModule mod = mod { decls = optStmts false emptyFlow Set.empty mod.decls }

optDef :: { name :: PyIdent, params :: Array PyIdent, body :: Array PyStmt } -> PyStmt
optDef d =
  let
    intVars = collectIntVarsStmts Set.empty d.body
  in
    PyDef (d { body = optStmts true emptyFlow intVars d.body })

optStmts :: Boolean -> FlowState -> Set String -> Array PyStmt -> Array PyStmt
optStmts inDef flow0 intVars stmts = (foldl step { flow: flow0, out: [] } stmts).out
  where
  step st stmt =
    let
      r = optStmt inDef st.flow intVars stmt
    in
      { flow: r.flow, out: st.out <> r.stmts }

optStmt
  :: Boolean -> FlowState -> Set String -> PyStmt -> { flow :: FlowState, stmts :: Array PyStmt }
optStmt inDef flow intVars = case _ of
  PyDef d -> { flow, stmts: [ optDef d ] }
  PyAssign lhs rhs ->
    let
      rhs' = optExpr flow intVars rhs
      flow' = updateFlowOnAssign flow intVars lhs rhs'
      stmts = case lhs of
        PyVar (Qualified Nothing lhsId) | inDef ->
          lowerAssignStmt (optIntSub flow intVars) (evalIntIv flow.ranges) lhsId rhs'
        _ -> [ PyAssign (optExpr flow intVars lhs) rhs' ]
    in
      { flow: flow', stmts }
  PyReturn (Just e) -> { flow, stmts: [ PyReturn (Just (optExpr flow intVars e)) ] }
  PyExprStmt e -> { flow, stmts: [ PyExprStmt (optExpr flow intVars e) ] }
  PyIf c t f -> optIfStmt inDef flow intVars c t f
  PyWhile c b ->
    let
      flowLoop = dropFlowBlocks flow Set.empty b
      c' = optExpr flowLoop intVars c
      b' = optStmts inDef (refineFlowCond true flowLoop intVars c') intVars b
    in
      { flow: flowLoop, stmts: [ PyWhile c' b' ] }
  PyForRange v lo hi b ->
    let
      lo' = optExpr flow intVars lo
      hi' = optExpr flow intVars hi
      flowBase = dropFlowBlocks flow (Set.singleton (identToString v)) b
      rangesBody = Map.insert (identToString v) (forRangeInterval flow.ranges lo' hi')
        flowBase.ranges
      b' = optStmts inDef (flowBase { ranges = rangesBody }) intVars b
    in
      { flow: flowBase, stmts: [ PyForRange v lo' hi' b' ] }
  PyForIn v it b ->
    let
      it' = optExpr flow intVars it
      flowBase = dropFlowBlocks flow (Set.singleton (identToString v)) b
    in
      { flow: flowBase, stmts: [ PyForIn v it' (optStmts inDef flowBase intVars b) ] }
  PyRaise e -> { flow, stmts: [ PyRaise (optExpr flow intVars e) ] }
  other -> { flow, stmts: [ other ] }

optIfStmt
  :: Boolean
  -> FlowState
  -> Set String
  -> PyExpr
  -> Array PyStmt
  -> Array PyStmt
  -> { flow :: FlowState, stmts :: Array PyStmt }
optIfStmt inDef flow intVars c t f =
  let
    c' = optExpr flow intVars c
    flowThen = refineFlowCond true flow intVars c'
    flowElse = refineFlowCond false flow intVars c'
    t' = optStmts inDef flowThen intVars t
    f' = optStmts inDef flowElse intVars f
    flowAfter =
      if Array.null f' && blockAlwaysExits t' then flowElse
      else if blockAlwaysExits f' && not (Array.null f') then flowThen
      else
        let
          dropped = dropFlowBlocks flow Set.empty (t <> f)
        in
          case extractIfCondFlag c' t' f' of
            Just (Tuple flag cs) -> dropped { conds = Map.insert flag cs dropped.conds }
            Nothing -> dropped
  in
    { flow: flowAfter, stmts: [ PyIf c' t' f' ] }

forRangeInterval :: RangeEnv -> PyExpr -> PyExpr -> Interval
forRangeInterval env lo hi =
  let
    loN = case lo of
      PyInt k -> Int.toNumber k
      _ -> (evalIntIv env lo).lo
    hiN = case hi of
      PyInt k -> Int.toNumber k - 1.0
      _ -> (evalIntIv env hi).hi - 1.0
  in
    { lo: loN, hi: max loN hiN }

updateFlowOnAssign :: FlowState -> Set String -> PyExpr -> PyExpr -> FlowState
updateFlowOnAssign flow intVars lhs rhs = case lhs of
  PyVar (Qualified Nothing id_) ->
    let
      k = identToString id_
      ranges' = case knownExprInterval flow intVars rhs of
        Just iv -> insertSafe k iv flow.ranges
        Nothing -> Map.delete k flow.ranges
      conds' = recordAssignCond flow.conds k rhs
      copies' = case rhs of
        PyVar (Qualified Nothing srcId) | Set.member (identToString srcId) intVars ->
          recordCopy flow.copies k (identToString srcId)
        _ -> dropCopyFor flow.copies (Set.singleton k)
    in
      { ranges: ranges', conds: conds', copies: copies' }
  PyTuple xs ->
    let
      mut = collectAssignedStmts Set.empty [ PyAssign lhs rhs ]
      ranges' = updateTupleRanges flow.ranges xs rhs
    in
      { ranges: ranges', conds: dropCondsFor flow.conds mut, copies: dropCopyFor flow.copies mut }
  _ -> flow

updateTupleRanges :: RangeEnv -> Array PyExpr -> PyExpr -> RangeEnv
updateTupleRanges env xs = case _ of
  PyTuple ys -> foldl
    ( \m (Tuple l r) -> case l of
        PyVar (Qualified Nothing id_) ->
          if isGuaranteedI32Rhs r then Map.delete (identToString id_) m
          else Map.insert (identToString id_) unboundedIv m
        _ -> m
    )
    env
    (Array.zip xs ys)
  _ -> foldl
    ( \m e -> case e of
        PyVar (Qualified Nothing id_) -> Map.delete (identToString id_) m
        _ -> m
    )
    env
    xs

knownExprInterval :: FlowState -> Set String -> PyExpr -> Maybe Interval
knownExprInterval flow intVars = case _ of
  PyInt k -> Just { lo: Int.toNumber k, hi: Int.toNumber k }
  PyBinary PyMod _ (PyInt m) | m > 0 -> Just { lo: 0.0, hi: Int.toNumber (m - 1) }
  PyBinary PyBitAnd _ (PyInt m) | m >= 0 -> Just { lo: 0.0, hi: Int.toNumber m }
  PyBinary PyBitAnd (PyInt m) _ | m >= 0 -> Just { lo: 0.0, hi: Int.toNumber m }
  PyBinary PyShr a (PyInt s) | s >= 0 && s <= 31 ->
    Just (evalIntIv flow.ranges (PyBinary PyShr a (PyInt s)))
  PyCall (PyRaw "ord") [ _ ] -> Just { lo: 0.0, hi: 1114111.0 }
  PyCall (PyRaw "len") [ _ ] -> Just { lo: 0.0, hi: i32Max }
  PyVar (Qualified Nothing id_) | Set.member (identToString id_) intVars ->
    Just (lookupInt flow.ranges (identToString id_))
  PyTernary c t f -> do
    ivT <- knownExprInterval (refineFlowCond true flow intVars c) intVars t
    ivF <- knownExprInterval (refineFlowCond false flow intVars c) intVars f
    pure (joinIv ivT ivF)
  e | isWrap32 e -> Just (intersect i32Full (evalIntIv flow.ranges e))
  e | isIntArithExpr intVars e -> Just (evalIntIv flow.ranges e)
  _ -> Nothing

isIntArithExpr :: Set String -> PyExpr -> Boolean
isIntArithExpr intVars = case _ of
  PyBinary op a b -> case op of
    PyAdd -> isKnownIntAtom intVars a && isKnownIntAtom intVars b
    PySub -> isKnownIntAtom intVars a && isKnownIntAtom intVars b
    PyMul -> isKnownIntAtom intVars a && isKnownIntAtom intVars b
    PyFloorDiv -> isKnownIntAtom intVars a && isKnownIntAtom intVars b
    _ -> false
  _ -> false

isKnownIntAtom :: Set String -> PyExpr -> Boolean
isKnownIntAtom intVars = case _ of
  PyInt _ -> true
  PyVar (Qualified Nothing id_) -> Set.member (identToString id_) intVars
  PyBinary PyMod _ (PyInt m) | m > 0 -> true
  PyBinary PyBitAnd _ (PyInt m) | m >= 0 -> true
  PyBinary PyBitAnd (PyInt m) _ | m >= 0 -> true
  PyBinary PyShr _ (PyInt s) | s >= 0 && s <= 31 -> true
  PyCall (PyRaw "len") [ _ ] -> true
  PyCall (PyRaw "ord") [ _ ] -> true
  e -> isWrap32 e || isIntArithExpr intVars e

refineFlowCond :: Boolean -> FlowState -> Set String -> PyExpr -> FlowState
refineFlowCond truth flow intVars expr =
  flow { ranges = refineCond truth flow.ranges flow.conds flow.copies intVars expr }

optExpr :: FlowState -> Set String -> PyExpr -> PyExpr
optExpr flow intVars expr = case unwrapWrap32 expr of
  Just inner ->
    let
      inner' = optIntSub flow intVars inner
      iv = evalIntIv flow.ranges inner'
    in
      if fitsI32 iv then inner' else wrap32 inner'
  Nothing -> case expr of
    PyList xs -> PyList (map (optExpr flow intVars) xs)
    PyTuple xs -> PyTuple (map (optExpr flow intVars) xs)
    PyDict ps -> PyDict (map (\(Tuple k v) -> Tuple k (optExpr flow intVars v)) ps)
    PyDictUpdate b ps ->
      PyDictUpdate (optExpr flow intVars b)
        (map (\(Tuple k v) -> Tuple k (optExpr flow intVars v)) ps)
    PyAttr e f -> PyAttr (optExpr flow intVars e) f
    PyIndex a i -> PyIndex (optExpr flow intVars a) (optExpr flow intVars i)
    PyCall f xs -> PyCall (optExpr flow intVars f) (map (optExpr flow intVars) xs)
    PyRuntimeCall h xs -> PyRuntimeCall h (map (optExpr flow intVars) xs)
    PyLambda ps b ->
      let
        pSet = Set.fromFoldable (map identToString ps)
        flow' =
          { ranges: foldl (flip Map.delete) flow.ranges pSet
          , conds: dropCondsFor flow.conds pSet
          , copies: dropCopyFor flow.copies pSet
          }
        iv' = Set.difference intVars pSet
      in
        PyLambda ps (optExpr flow' iv' b)
    PyUnary op e -> PyUnary op (optExpr flow intVars e)
    PyBinary op a b -> PyBinary op (optExpr flow intVars a) (optExpr flow intVars b)
    PyTernary c t f ->
      let
        c' = optExpr flow intVars c
        flowT = refineFlowCond true flow intVars c'
        flowF = refineFlowCond false flow intVars c'
      in
        PyTernary c' (optExpr flowT intVars t) (optExpr flowF intVars f)
    PyTypeIs e q -> PyTypeIs (optExpr flow intVars e) q
    other -> other

optIntSub :: FlowState -> Set String -> PyExpr -> PyExpr
optIntSub flow intVars expr = case unwrapWrap32 expr of
  Just inner ->
    let
      inner' = optIntSub flow intVars inner
      iv = evalIntIv flow.ranges inner'
    in
      if fitsI32 iv then inner' else wrap32 inner'
  Nothing -> case expr of
    PyCall (PyRaw "int")
      [ PyBinary PyMul (PyCall (PyRaw "float") [ a ]) (PyCall (PyRaw "float") [ b ]) ] ->
      let
        a' = optExpr flow intVars a
        b' = optExpr flow intVars b
        ia = evalIntIv flow.ranges a'
        ib = evalIntIv flow.ranges b'
      in
        if fitsExactF64Mul ia ib then PyBinary PyMul a' b'
        else
          PyCall (PyRaw "int")
            [ PyBinary PyMul (PyCall (PyRaw "float") [ a' ]) (PyCall (PyRaw "float") [ b' ]) ]
    PyBinary op a b | op == PyAdd || op == PySub || op == PyMul ->
      PyBinary op (optIntSub flow intVars a) (optIntSub flow intVars b)
    PyUnary PyNeg a -> PyUnary PyNeg (optIntSub flow intVars a)
    other -> optExpr flow intVars other

dropFlowBlocks :: FlowState -> Set String -> Array PyStmt -> FlowState
dropFlowBlocks flow extraMut stmts =
  let
    mut = Set.union extraMut (collectAssignedStmts Set.empty stmts)
    unw = collectUnwrappedAssignedStmts Set.empty stmts
    ranges' = foldl (\m k -> Map.insert k unboundedIv m) (foldl (flip Map.delete) flow.ranges mut)
      unw
  in
    { ranges: ranges', conds: dropCondsFor flow.conds mut, copies: dropCopyFor flow.copies mut }
