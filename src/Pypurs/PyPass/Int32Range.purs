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
  , lookupInt
  , unboundedIv
  , unwrapWrap32
  , wrap32
  )
import PureScript.Backend.Optimizer.CoreFn (Qualified(..))

optimizeModule :: PyModule -> PyModule
optimizeModule mod = mod { decls = optStmts false Map.empty Set.empty mod.decls }

optDef :: { name :: PyIdent, params :: Array PyIdent, body :: Array PyStmt } -> PyStmt
optDef d =
  let
    intVars = collectIntVarsStmts Set.empty d.body
  in
    PyDef (d { body = optStmts true Map.empty intVars d.body })

optStmts :: Boolean -> RangeEnv -> Set String -> Array PyStmt -> Array PyStmt
optStmts inDef env0 intVars stmts = (foldl step { env: env0, out: [] } stmts).out
  where
  step st stmt =
    let
      r = optStmt inDef st.env intVars stmt
    in
      { env: r.env, out: st.out <> r.stmts }

optStmt :: Boolean -> RangeEnv -> Set String -> PyStmt -> { env :: RangeEnv, stmts :: Array PyStmt }
optStmt inDef env intVars = case _ of
  PyDef d -> { env, stmts: [ optDef d ] }
  PyAssign lhs rhs ->
    let
      rhs' = optExpr env intVars rhs
      env' = updateEnvOnAssign env intVars lhs rhs'
      stmts = case lhs of
        PyVar (Qualified Nothing lhsId) | inDef ->
          lowerAssignStmt (optIntSub env intVars) (evalIntIv env) lhsId rhs'
        _ -> [ PyAssign (optExpr env intVars lhs) rhs' ]
    in
      { env: env', stmts }
  PyReturn (Just e) -> { env, stmts: [ PyReturn (Just (optExpr env intVars e)) ] }
  PyExprStmt e -> { env, stmts: [ PyExprStmt (optExpr env intVars e) ] }
  PyIf c t f ->
    let
      c' = optExpr env intVars c
      envThen = refineCond true env intVars c'
      envElse = refineCond false env intVars c'
      t' = optStmts inDef envThen intVars t
      f' = optStmts inDef envElse intVars f
      envAfter =
        if Array.null f' && blockAlwaysExits t' then envElse
        else if blockAlwaysExits f' && not (Array.null f') then envThen
        else dropBlocks env Set.empty (t <> f)
    in
      { env: envAfter, stmts: [ PyIf c' t' f' ] }
  PyWhile c b ->
    let
      envLoop = dropBlocks env Set.empty b
      c' = optExpr envLoop intVars c
      b' = optStmts inDef (refineCond true envLoop intVars c') intVars b
    in
      { env: envLoop, stmts: [ PyWhile c' b' ] }
  PyForRange v lo hi b ->
    let
      lo' = optExpr env intVars lo
      hi' = optExpr env intVars hi
      envBase = dropBlocks env (Set.singleton (identToString v)) b
      envBody = Map.insert (identToString v) (forRangeInterval env lo' hi') envBase
    in
      { env: envBase, stmts: [ PyForRange v lo' hi' (optStmts inDef envBody intVars b) ] }
  PyForIn v it b ->
    let
      it' = optExpr env intVars it
      envBase = dropBlocks env (Set.singleton (identToString v)) b
    in
      { env: envBase, stmts: [ PyForIn v it' (optStmts inDef envBase intVars b) ] }
  PyRaise e -> { env, stmts: [ PyRaise (optExpr env intVars e) ] }
  other -> { env, stmts: [ other ] }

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

updateEnvOnAssign :: RangeEnv -> Set String -> PyExpr -> PyExpr -> RangeEnv
updateEnvOnAssign env intVars lhs rhs = case lhs of
  PyVar (Qualified Nothing id_) ->
    let
      k = identToString id_
    in
      case knownExprInterval env intVars rhs of
        Just iv -> insertSafe k iv env
        Nothing -> Map.delete k env
  PyTuple xs -> case rhs of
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
  _ -> env

knownExprInterval :: RangeEnv -> Set String -> PyExpr -> Maybe Interval
knownExprInterval env intVars = case _ of
  PyInt k -> Just { lo: Int.toNumber k, hi: Int.toNumber k }
  PyBinary PyMod _ (PyInt m) | m > 0 -> Just { lo: 0.0, hi: Int.toNumber (m - 1) }
  PyBinary PyBitAnd _ (PyInt m) | m >= 0 -> Just { lo: 0.0, hi: Int.toNumber m }
  PyBinary PyBitAnd (PyInt m) _ | m >= 0 -> Just { lo: 0.0, hi: Int.toNumber m }
  PyCall (PyRaw "ord") [ _ ] -> Just { lo: 0.0, hi: 1114111.0 }
  PyCall (PyRaw "len") [ _ ] -> Just { lo: 0.0, hi: i32Max }
  PyVar (Qualified Nothing id_) | Set.member (identToString id_) intVars ->
    Just (lookupInt env (identToString id_))
  e | isWrap32 e -> Just (intersect i32Full (evalIntIv env e))
  e | isIntArithExpr intVars e -> Just (evalIntIv env e)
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
  PyCall (PyRaw "len") [ _ ] -> true
  PyCall (PyRaw "ord") [ _ ] -> true
  e -> isWrap32 e || isIntArithExpr intVars e

refineCond :: Boolean -> RangeEnv -> Set String -> PyExpr -> RangeEnv
refineCond truth env intVars = case _ of
  PyBinary PyAnd a b | truth -> refineCond true (refineCond true env intVars a) intVars b
  PyBinary PyOr a b | not truth -> refineCond false (refineCond false env intVars a) intVars b
  PyUnary PyNot inner -> refineCond (not truth) env intVars inner
  PyBinary op a b -> refineCmp (if truth then op else negateCmp op) env intVars a b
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

refineCmp :: PyBinaryOp -> RangeEnv -> Set String -> PyExpr -> PyExpr -> RangeEnv
refineCmp op env intVars a b = case op of
  PyLt -> case a, b of
    PyVar (Qualified Nothing v), rhs | Set.member (identToString v) intVars ->
      let
        k = identToString v
        cur = lookupInt env k
      in
        insertSafe k (intersect cur { lo: cur.lo, hi: (evalIntIv env rhs).hi - 1.0 }) env
    PyInt loK, PyVar (Qualified Nothing v) | Set.member (identToString v) intVars ->
      let
        k = identToString v
        cur = lookupInt env k
      in
        insertSafe k (intersect cur { lo: Int.toNumber loK + 1.0, hi: cur.hi }) env
    _, _ -> env
  PyLte -> case a, b of
    PyVar (Qualified Nothing v), rhs | Set.member (identToString v) intVars ->
      let
        k = identToString v
        cur = lookupInt env k
      in
        insertSafe k (intersect cur { lo: cur.lo, hi: (evalIntIv env rhs).hi }) env
    PyInt loK, PyVar (Qualified Nothing v) | Set.member (identToString v) intVars ->
      let
        k = identToString v
        cur = lookupInt env k
      in
        insertSafe k (intersect cur { lo: Int.toNumber loK, hi: cur.hi }) env
    _, _ -> env
  PyGt -> case a, b of
    PyVar (Qualified Nothing v), rhs | Set.member (identToString v) intVars ->
      let
        k = identToString v
        cur = lookupInt env k
      in
        insertSafe k (intersect cur { lo: (evalIntIv env rhs).lo + 1.0, hi: cur.hi }) env
    _, _ -> env
  PyGte -> case a, b of
    PyVar (Qualified Nothing v), rhs | Set.member (identToString v) intVars ->
      let
        k = identToString v
        cur = lookupInt env k
      in
        insertSafe k (intersect cur { lo: (evalIntIv env rhs).lo, hi: cur.hi }) env
    _, _ -> env
  PyNeq -> case a, b of
    PyVar (Qualified Nothing v), PyInt c | Set.member (identToString v) intVars ->
      let
        k = identToString v
        cur = lookupInt env k
        cn = Int.toNumber c
      in
        if cur.lo == cn then insertSafe k { lo: cn + 1.0, hi: cur.hi } env
        else if cur.hi == cn then insertSafe k { lo: cur.lo, hi: cn - 1.0 } env
        else env
    _, _ -> env
  _ -> env

optExpr :: RangeEnv -> Set String -> PyExpr -> PyExpr
optExpr env intVars expr = case unwrapWrap32 expr of
  Just inner ->
    let
      inner' = optIntSub env intVars inner
      iv = evalIntIv env inner'
    in
      if fitsI32 iv then inner' else wrap32 inner'
  Nothing -> case expr of
    PyList xs -> PyList (map (optExpr env intVars) xs)
    PyTuple xs -> PyTuple (map (optExpr env intVars) xs)
    PyDict ps -> PyDict (map (\(Tuple k v) -> Tuple k (optExpr env intVars v)) ps)
    PyDictUpdate b ps ->
      PyDictUpdate (optExpr env intVars b)
        (map (\(Tuple k v) -> Tuple k (optExpr env intVars v)) ps)
    PyAttr e f -> PyAttr (optExpr env intVars e) f
    PyIndex a i -> PyIndex (optExpr env intVars a) (optExpr env intVars i)
    PyCall f xs -> PyCall (optExpr env intVars f) (map (optExpr env intVars) xs)
    PyRuntimeCall h xs -> PyRuntimeCall h (map (optExpr env intVars) xs)
    PyLambda ps b ->
      let
        env' = foldl (\m p -> Map.delete (identToString p) m) env ps
        iv' = foldl (\s p -> Set.delete (identToString p) s) intVars ps
      in
        PyLambda ps (optExpr env' iv' b)
    PyUnary op e -> PyUnary op (optExpr env intVars e)
    PyBinary op a b -> PyBinary op (optExpr env intVars a) (optExpr env intVars b)
    PyTernary c t f ->
      let
        c' = optExpr env intVars c
        envT = refineCond true env intVars c'
        envF = refineCond false env intVars c'
      in
        PyTernary c' (optExpr envT intVars t) (optExpr envF intVars f)
    PyTypeIs e q -> PyTypeIs (optExpr env intVars e) q
    other -> other

optIntSub :: RangeEnv -> Set String -> PyExpr -> PyExpr
optIntSub env intVars expr = case unwrapWrap32 expr of
  Just inner ->
    let
      inner' = optIntSub env intVars inner
      iv = evalIntIv env inner'
    in
      if fitsI32 iv then inner' else wrap32 inner'
  Nothing -> case expr of
    PyCall (PyRaw "int")
      [ PyBinary PyMul (PyCall (PyRaw "float") [ a ]) (PyCall (PyRaw "float") [ b ]) ] ->
      let
        a' = optExpr env intVars a
        b' = optExpr env intVars b
        ia = evalIntIv env a'
        ib = evalIntIv env b'
      in
        if fitsExactF64Mul ia ib then PyBinary PyMul a' b'
        else
          PyCall (PyRaw "int")
            [ PyBinary PyMul (PyCall (PyRaw "float") [ a' ]) (PyCall (PyRaw "float") [ b' ]) ]
    PyBinary op a b | op == PyAdd || op == PySub || op == PyMul ->
      PyBinary op (optIntSub env intVars a) (optIntSub env intVars b)
    PyUnary PyNeg a -> PyUnary PyNeg (optIntSub env intVars a)
    other -> optExpr env intVars other

dropBlocks :: RangeEnv -> Set String -> Array PyStmt -> RangeEnv
dropBlocks env extraMut stmts =
  let
    mut = Set.union extraMut (collectAssignedStmts Set.empty stmts)
    unw = collectUnwrappedAssignedStmts Set.empty stmts
  in
    foldl (\m k -> Map.insert k unboundedIv m) (foldl (flip Map.delete) env mut) unw

collectIntVarsStmts :: Set String -> Array PyStmt -> Set String
collectIntVarsStmts acc stmts = foldl collectIntVarsStmt acc stmts

collectIntVarsStmt :: Set String -> PyStmt -> Set String
collectIntVarsStmt acc = case _ of
  PyAssign (PyVar (Qualified Nothing id_)) (PyInt _) -> Set.insert (identToString id_) acc
  PyAssign (PyVar (Qualified Nothing id_)) rhs | isWrap32 rhs ->
    collectIntVarsExpr (Set.insert (identToString id_) acc) rhs
  PyAssign _ rhs -> collectIntVarsExpr acc rhs
  PyReturn (Just e) -> collectIntVarsExpr acc e
  PyExprStmt e -> collectIntVarsExpr acc e
  PyIf c t f -> collectIntVarsStmts (collectIntVarsStmts (collectIntVarsExpr acc c) t) f
  PyWhile c b -> collectIntVarsStmts (collectIntVarsExpr acc c) b
  PyForRange v lo hi b ->
    collectIntVarsStmts
      (collectIntVarsExpr (collectIntVarsExpr (Set.insert (identToString v) acc) lo) hi)
      b
  PyForIn _ it b -> collectIntVarsStmts (collectIntVarsExpr acc it) b
  _ -> acc

collectIntVarsExpr :: Set String -> PyExpr -> Set String
collectIntVarsExpr acc expr = case unwrapWrap32 expr of
  Just inner -> collectIntOperands acc inner
  Nothing -> case expr of
    PyList xs -> foldl collectIntVarsExpr acc xs
    PyTuple xs -> foldl collectIntVarsExpr acc xs
    PyDict ps -> foldl (\a (Tuple _ e) -> collectIntVarsExpr a e) acc ps
    PyDictUpdate b ps ->
      foldl (\a (Tuple _ e) -> collectIntVarsExpr a e) (collectIntVarsExpr acc b) ps
    PyAttr e _ -> collectIntVarsExpr acc e
    PyIndex a i -> collectIntVarsExpr (collectIntVarsExpr acc a) i
    PyCall f xs -> foldl collectIntVarsExpr (collectIntVarsExpr acc f) xs
    PyRuntimeCall _ xs -> foldl collectIntVarsExpr acc xs
    PyUnary _ e -> collectIntVarsExpr acc e
    PyBinary _ a b -> collectIntVarsExpr (collectIntVarsExpr acc a) b
    PyTernary c t f -> collectIntVarsExpr (collectIntVarsExpr (collectIntVarsExpr acc c) t) f
    _ -> acc

collectIntOperands :: Set String -> PyExpr -> Set String
collectIntOperands acc = case _ of
  PyVar (Qualified Nothing id_) -> Set.insert (identToString id_) acc
  PyBinary op a b | op == PyAdd || op == PySub || op == PyMul || op == PyFloorDiv || op == PyMod ->
    collectIntOperands (collectIntOperands acc a) b
  PyCall (PyRaw "int")
    [ PyBinary PyMul (PyCall (PyRaw "float") [ a ]) (PyCall (PyRaw "float") [ b ]) ] ->
    collectIntOperands (collectIntOperands acc a) b
  PyUnary PyNeg a -> collectIntOperands acc a
  other -> collectIntVarsExpr acc other
