-- | Pure Python AST pass eliminating ephemeral `Maybe` tuple allocations when
-- | immediately produced as `((1, val) if cond else (0,))` and consumed by tag match.
module Pypurs.PyPass.MaybeDeforest
  ( deforestModule
  ) where

import Prelude

import Data.Array as Array
import Data.Foldable (foldl)
import Data.Maybe (Maybe(..))
import Data.Tuple (Tuple(..))
import Pypurs.PyAst (PyBinaryOp(..), PyExpr(..), PyIdent, PyModule, PyStmt(..), identToString)
import PureScript.Backend.Optimizer.CoreFn (Qualified(..))

deforestModule :: PyModule -> PyModule
deforestModule mod = mod { decls = map optStmt mod.decls }

optStmt :: PyStmt -> PyStmt
optStmt = case _ of
  PyDef d -> PyDef (d { body = optStmts d.body })
  PyIf c t f -> PyIf c (optStmts t) (optStmts f)
  PyWhile c b -> PyWhile c (optStmts b)
  PyForRange v lo hi b -> PyForRange v lo hi (optStmts b)
  PyForIn v it b -> PyForIn v it (optStmts b)
  other -> other

optStmts :: Array PyStmt -> Array PyStmt
optStmts stmts0 = go 0 [] (map optStmt stmts0)
  where
  n = Array.length stmts0
  go i acc arr
    | i >= n = acc
    | otherwise = case Array.index arr i, Array.index arr (i + 1) of
        Just
          ( PyAssign (PyVar (Qualified Nothing vId))
              (PyTernary cond (PyTuple [ PyInt 1, val ]) (PyTuple [ PyInt 0 ]))
          ),
        Just (PyReturn (Just retExpr))
          | Just fused <- fuseMaybeMatch vId cond val retExpr ->
              go (i + 2) (Array.snoc acc (PyReturn (Just fused))) arr
        Just
          ( PyAssign (PyVar (Qualified Nothing vId))
              (PyTernary cond (PyTuple [ PyInt 1, val ]) (PyTuple [ PyInt 0 ]))
          ),
        Just (PyAssign lhs rhs)
          | Just fused <- fuseMaybeMatch vId cond val rhs
          , not (usedInTail (identToString vId) (Array.drop (i + 2) arr)) ->
              go (i + 2) (Array.snoc acc (PyAssign lhs fused)) arr
        Just s, _ -> go (i + 1) (Array.snoc acc s) arr
        Nothing, _ -> acc

-- | Match `defVal if v[0] == 0 else (body(v[1]) if v[0] == 1 else fail)` (or swapped arm order)
-- | where `v` is never referenced outside `v[0]` and `v[1]`.
fuseMaybeMatch :: PyIdent -> PyExpr -> PyExpr -> PyExpr -> Maybe PyExpr
fuseMaybeMatch vId cond val = case _ of
  PyTernary (PyBinary PyEq (PyIndex (PyVar (Qualified Nothing v1)) (PyInt 0)) (PyInt 0))
    nothingExpr
    ( PyTernary (PyBinary PyEq (PyIndex (PyVar (Qualified Nothing v2)) (PyInt 0)) (PyInt 1))
        justExpr
        (PyRuntimeCall _ _)
    )
    | v1 == vId && v2 == vId -> finish nothingExpr justExpr
  PyTernary (PyBinary PyEq (PyIndex (PyVar (Qualified Nothing v1)) (PyInt 0)) (PyInt 1))
    justExpr
    ( PyTernary (PyBinary PyEq (PyIndex (PyVar (Qualified Nothing v2)) (PyInt 0)) (PyInt 0))
        nothingExpr
        (PyRuntimeCall _ _)
    )
    | v1 == vId && v2 == vId -> finish nothingExpr justExpr
  PyTernary (PyBinary PyEq (PyIndex (PyVar (Qualified Nothing v1)) (PyInt 0)) (PyInt 1))
    justExpr
    nothingExpr
    | v1 == vId -> finish nothingExpr justExpr
  PyTernary (PyBinary PyEq (PyIndex (PyVar (Qualified Nothing v1)) (PyInt 0)) (PyInt 0))
    nothingExpr
    justExpr
    | v1 == vId -> finish nothingExpr justExpr
  _ -> Nothing
  where
  key = identToString vId
  finish nothingExpr justExpr =
    if mentionsExpr key nothingExpr then Nothing
    else if countRawVar key justExpr == 1 && countPayloadUse vId justExpr == 1 then
      Just (PyTernary cond (replacePayload vId val justExpr) nothingExpr)
    else if countRawVar key justExpr == 0 then
      Just (PyTernary cond justExpr nothingExpr)
    else Nothing

countRawVar :: String -> PyExpr -> Int
countRawVar key = go
  where
  go = case _ of
    PyVar (Qualified Nothing id_) -> if identToString id_ == key then 1 else 0
    PyList xs -> foldl (\a x -> a + go x) 0 xs
    PyTuple xs -> foldl (\a x -> a + go x) 0 xs
    PyDict ps -> foldl (\a (Tuple _ x) -> a + go x) 0 ps
    PyDictUpdate b ps -> foldl (\a (Tuple _ x) -> a + go x) (go b) ps
    PyAttr e _ -> go e
    PyIndex e i -> go e + go i
    PyCall f xs -> foldl (\a x -> a + go x) (go f) xs
    PyRuntimeCall _ xs -> foldl (\a x -> a + go x) 0 xs
    PyLambda _ b -> go b
    PyUnary _ e -> go e
    PyBinary _ a b -> go a + go b
    PyTernary c t f -> go c + go t + go f
    PyTypeIs e _ -> go e
    _ -> 0

countPayloadUse :: PyIdent -> PyExpr -> Int
countPayloadUse vId = go
  where
  go = case _ of
    PyIndex (PyVar (Qualified Nothing id_)) (PyInt 1) | id_ == vId -> 1
    PyList xs -> foldl (\a x -> a + go x) 0 xs
    PyTuple xs -> foldl (\a x -> a + go x) 0 xs
    PyDict ps -> foldl (\a (Tuple _ x) -> a + go x) 0 ps
    PyDictUpdate b ps -> foldl (\a (Tuple _ x) -> a + go x) (go b) ps
    PyAttr e _ -> go e
    PyIndex e i -> go e + go i
    PyCall f xs -> foldl (\a x -> a + go x) (go f) xs
    PyRuntimeCall _ xs -> foldl (\a x -> a + go x) 0 xs
    PyLambda _ b -> go b
    PyUnary _ e -> go e
    PyBinary _ a b -> go a + go b
    PyTernary c t f -> go c + go t + go f
    PyTypeIs e _ -> go e
    _ -> 0

replacePayload :: PyIdent -> PyExpr -> PyExpr -> PyExpr
replacePayload vId repl = go
  where
  go = case _ of
    PyIndex (PyVar (Qualified Nothing id_)) (PyInt 1) | id_ == vId -> repl
    PyList xs -> PyList (map go xs)
    PyTuple xs -> PyTuple (map go xs)
    PyDict ps -> PyDict (map (\(Tuple k v) -> Tuple k (go v)) ps)
    PyDictUpdate b ps -> PyDictUpdate (go b) (map (\(Tuple k v) -> Tuple k (go v)) ps)
    PyAttr e f -> PyAttr (go e) f
    PyIndex e i -> PyIndex (go e) (go i)
    PyCall f xs -> PyCall (go f) (map go xs)
    PyRuntimeCall h xs -> PyRuntimeCall h (map go xs)
    PyLambda ps b -> PyLambda ps (go b)
    PyUnary op e -> PyUnary op (go e)
    PyBinary op a b -> PyBinary op (go a) (go b)
    PyTernary c t f -> PyTernary (go c) (go t) (go f)
    PyTypeIs e q -> PyTypeIs (go e) q
    other -> other

mentionsExpr :: String -> PyExpr -> Boolean
mentionsExpr key e = countRawVar key e > 0

usedInTail :: String -> Array PyStmt -> Boolean
usedInTail key = Array.any checkStmt
  where
  checkStmt = case _ of
    PyDef d -> Array.any checkStmt d.body
    PyAssign l r -> mentionsExpr key l || mentionsExpr key r
    PyReturn (Just e) -> mentionsExpr key e
    PyExprStmt e -> mentionsExpr key e
    PyIf c t f -> mentionsExpr key c || Array.any checkStmt t || Array.any checkStmt f
    PyWhile c b -> mentionsExpr key c || Array.any checkStmt b
    PyForRange _ lo hi b -> mentionsExpr key lo || mentionsExpr key hi || Array.any checkStmt b
    PyForIn _ it b -> mentionsExpr key it || Array.any checkStmt b
    PyRaise e -> mentionsExpr key e
    _ -> false
