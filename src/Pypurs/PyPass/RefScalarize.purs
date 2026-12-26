-- | General, multi-type scalarization of local non-escaping `_rt.Ref(init)`
-- | allocations inside function bodies.
-- |
-- | Rewrites `r = _rt.Ref(init)`, `(r).value`, and `(r).value = rhs` into plain
-- | Python local variable operations whenever `r` is never aliased, passed,
-- | stored, returned, reassigned to a non-Ref, or captured by a lambda/nested
-- | `def`. Works uniformly across all types (Int, Number, String, Boolean,
-- | Record, ADT, newtype).
module Pypurs.PyPass.RefScalarize
  ( optimizeModule
  ) where

import Prelude

import Data.Foldable (foldl)
import Data.Maybe (Maybe(..))
import Data.Set (Set)
import Data.Set as Set
import Data.Tuple (Tuple(..))
import Pypurs.PyAst (PyExpr(..), PyIdent, PyModule, PyStmt(..), identToString)
import Pypurs.RuntimeNames as RN
import PureScript.Backend.Optimizer.CoreFn (Qualified(..))

optimizeModule :: PyModule -> PyModule
optimizeModule mod = mod { decls = map optTopStmt mod.decls }

optTopStmt :: PyStmt -> PyStmt
optTopStmt = case _ of
  PyDef d -> PyDef (optDef d)
  PyIf c t f -> PyIf c (map optTopStmt t) (map optTopStmt f)
  PyWhile c b -> PyWhile c (map optTopStmt b)
  PyForRange v lo hi b -> PyForRange v lo hi (map optTopStmt b)
  PyForIn v it b -> PyForIn v it (map optTopStmt b)
  other -> other

optDef
  :: { name :: PyIdent, params :: Array PyIdent, body :: Array PyStmt }
  -> { name :: PyIdent, params :: Array PyIdent, body :: Array PyStmt }
optDef d =
  let
    nestedOpt = map optNestedDef d.body
    seedBad = Set.insert (identToString d.name) (Set.fromFoldable (map identToString d.params))
    scan = scanStmts { cands: Set.empty, bad: seedBad } nestedOpt
    scalars = Set.difference scan.cands scan.bad
  in
    if Set.isEmpty scalars then d { body = nestedOpt }
    else d { body = map (rewriteStmt scalars) nestedOpt }

optNestedDef :: PyStmt -> PyStmt
optNestedDef = case _ of
  PyDef d -> PyDef (optDef d)
  PyIf c t f -> PyIf c (map optNestedDef t) (map optNestedDef f)
  PyWhile c b -> PyWhile c (map optNestedDef b)
  PyForRange v lo hi b -> PyForRange v lo hi (map optNestedDef b)
  PyForIn v it b -> PyForIn v it (map optNestedDef b)
  other -> other

type ScanState = { cands :: Set String, bad :: Set String }

addBad :: String -> ScanState -> ScanState
addBad k st = st { bad = Set.insert k st.bad }

addCand :: String -> ScanState -> ScanState
addCand k st = st { cands = Set.insert k st.cands }

scanStmts :: ScanState -> Array PyStmt -> ScanState
scanStmts st stmts = foldl scanStmt st stmts

scanStmt :: ScanState -> PyStmt -> ScanState
scanStmt st = case _ of
  PyAssign (PyVar (Qualified Nothing id_)) (PyRuntimeCall h [ init ]) | h == RN.refClass ->
    scanExpr (addCand (identToString id_) st) init
  PyAssign (PyVar (Qualified Nothing id_)) rhs ->
    scanExpr (addBad (identToString id_) st) rhs
  PyAssign (PyAttr (PyVar (Qualified Nothing _)) "value") rhs ->
    scanExpr st rhs
  PyAssign (PyTuple xs) rhs ->
    let
      st1 = foldl (\a e -> scanExprAllBad a e) st xs
    in
      scanExpr st1 rhs
  PyAssign lhs rhs ->
    scanExpr (scanExpr st lhs) rhs
  PyReturn (Just e) -> scanExpr st e
  PyExprStmt e -> scanExpr st e
  PyIf c t f -> scanStmts (scanStmts (scanExpr st c) t) f
  PyWhile c b -> scanStmts (scanExpr st c) b
  PyForRange v lo hi b ->
    scanStmts (scanExpr (scanExpr (addBad (identToString v) st) lo) hi) b
  PyForIn v it b ->
    scanStmts (scanExpr (addBad (identToString v) st) it) b
  PyRaise e -> scanExpr st e
  PyNonlocal ids -> foldl (\a id_ -> addBad (identToString id_) a) st ids
  -- Any reference inside a nested def escapes this frame's scalar scope.
  PyDef inner ->
    let
      st1 = addBad (identToString inner.name) st
    in
      scanStmtsAllBad st1 inner.body
  _ -> st

scanExpr :: ScanState -> PyExpr -> ScanState
scanExpr st = case _ of
  PyAttr (PyVar (Qualified Nothing _)) "value" -> st
  PyVar (Qualified Nothing id_) -> addBad (identToString id_) st
  PyList xs -> foldl scanExpr st xs
  PyTuple xs -> foldl scanExpr st xs
  PyDict ps -> foldl (\a (Tuple _ v) -> scanExpr a v) st ps
  PyDictUpdate b ps -> foldl (\a (Tuple _ v) -> scanExpr a v) (scanExpr st b) ps
  PyAttr e _ -> scanExpr st e
  PyIndex a i -> scanExpr (scanExpr st a) i
  PyCall f xs -> foldl scanExpr (scanExpr st f) xs
  PyRuntimeCall _ xs -> foldl scanExpr st xs
  -- Any reference captured by a lambda escapes scalar scope.
  PyLambda _ body -> scanExprAllBad st body
  PyUnary _ e -> scanExpr st e
  PyBinary _ a b -> scanExpr (scanExpr st a) b
  PyTernary c t f -> scanExpr (scanExpr (scanExpr st c) t) f
  PyTypeIs e _ -> scanExpr st e
  _ -> st

scanStmtsAllBad :: ScanState -> Array PyStmt -> ScanState
scanStmtsAllBad st stmts = foldl scanStmtAllBad st stmts

scanStmtAllBad :: ScanState -> PyStmt -> ScanState
scanStmtAllBad st = case _ of
  PyDef d -> scanStmtsAllBad (addBad (identToString d.name) st) d.body
  PyAssign l r -> scanExprAllBad (scanExprAllBad st l) r
  PyReturn (Just e) -> scanExprAllBad st e
  PyExprStmt e -> scanExprAllBad st e
  PyIf c t f -> scanStmtsAllBad (scanStmtsAllBad (scanExprAllBad st c) t) f
  PyWhile c b -> scanStmtsAllBad (scanExprAllBad st c) b
  PyForRange v lo hi b ->
    scanStmtsAllBad (scanExprAllBad (scanExprAllBad (addBad (identToString v) st) lo) hi) b
  PyForIn v it b -> scanStmtsAllBad (scanExprAllBad (addBad (identToString v) st) it) b
  PyRaise e -> scanExprAllBad st e
  PyNonlocal ids -> foldl (\a id_ -> addBad (identToString id_) a) st ids
  _ -> st

scanExprAllBad :: ScanState -> PyExpr -> ScanState
scanExprAllBad st = case _ of
  PyVar (Qualified Nothing id_) -> addBad (identToString id_) st
  PyList xs -> foldl scanExprAllBad st xs
  PyTuple xs -> foldl scanExprAllBad st xs
  PyDict ps -> foldl (\a (Tuple _ v) -> scanExprAllBad a v) st ps
  PyDictUpdate b ps -> foldl (\a (Tuple _ v) -> scanExprAllBad a v) (scanExprAllBad st b) ps
  PyAttr e _ -> scanExprAllBad st e
  PyIndex a i -> scanExprAllBad (scanExprAllBad st a) i
  PyCall f xs -> foldl scanExprAllBad (scanExprAllBad st f) xs
  PyRuntimeCall _ xs -> foldl scanExprAllBad st xs
  PyLambda _ b -> scanExprAllBad st b
  PyUnary _ e -> scanExprAllBad st e
  PyBinary _ a b -> scanExprAllBad (scanExprAllBad st a) b
  PyTernary c t f -> scanExprAllBad (scanExprAllBad (scanExprAllBad st c) t) f
  PyTypeIs e _ -> scanExprAllBad st e
  _ -> st

rewriteStmt :: Set String -> PyStmt -> PyStmt
rewriteStmt scalars = case _ of
  PyAssign (PyVar (Qualified Nothing id_)) (PyRuntimeCall h [ init ])
    | h == RN.refClass && Set.member (identToString id_) scalars ->
        PyAssign (PyVar (Qualified Nothing id_)) (rewriteExpr scalars init)
  PyAssign (PyAttr (PyVar (Qualified Nothing id_)) "value") rhs
    | Set.member (identToString id_) scalars ->
        PyAssign (PyVar (Qualified Nothing id_)) (rewriteExpr scalars rhs)
  PyAssign l r -> PyAssign (rewriteExpr scalars l) (rewriteExpr scalars r)
  PyReturn (Just e) -> PyReturn (Just (rewriteExpr scalars e))
  PyExprStmt e -> PyExprStmt (rewriteExpr scalars e)
  PyIf c t f -> PyIf (rewriteExpr scalars c) (map (rewriteStmt scalars) t)
    (map (rewriteStmt scalars) f)
  PyWhile c b -> PyWhile (rewriteExpr scalars c) (map (rewriteStmt scalars) b)
  PyForRange v lo hi b ->
    PyForRange v (rewriteExpr scalars lo) (rewriteExpr scalars hi) (map (rewriteStmt scalars) b)
  PyForIn v it b -> PyForIn v (rewriteExpr scalars it) (map (rewriteStmt scalars) b)
  PyRaise e -> PyRaise (rewriteExpr scalars e)
  other -> other

rewriteExpr :: Set String -> PyExpr -> PyExpr
rewriteExpr scalars = case _ of
  PyAttr (PyVar (Qualified Nothing id_)) "value"
    | Set.member (identToString id_) scalars ->
        PyVar (Qualified Nothing id_)
  PyList xs -> PyList (map (rewriteExpr scalars) xs)
  PyTuple xs -> PyTuple (map (rewriteExpr scalars) xs)
  PyDict ps -> PyDict (map (\(Tuple k v) -> Tuple k (rewriteExpr scalars v)) ps)
  PyDictUpdate b ps ->
    PyDictUpdate (rewriteExpr scalars b)
      (map (\(Tuple k v) -> Tuple k (rewriteExpr scalars v)) ps)
  PyAttr e f -> PyAttr (rewriteExpr scalars e) f
  PyIndex a i -> PyIndex (rewriteExpr scalars a) (rewriteExpr scalars i)
  PyCall f xs -> PyCall (rewriteExpr scalars f) (map (rewriteExpr scalars) xs)
  PyRuntimeCall h xs -> PyRuntimeCall h (map (rewriteExpr scalars) xs)
  PyUnary op e -> PyUnary op (rewriteExpr scalars e)
  PyBinary op a b -> PyBinary op (rewriteExpr scalars a) (rewriteExpr scalars b)
  PyTernary c t f ->
    PyTernary (rewriteExpr scalars c) (rewriteExpr scalars t) (rewriteExpr scalars f)
  PyTypeIs e q -> PyTypeIs (rewriteExpr scalars e) q
  other -> other
