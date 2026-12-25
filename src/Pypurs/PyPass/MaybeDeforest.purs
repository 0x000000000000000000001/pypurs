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
        Just
          ( PyAssign (PyVar (Qualified Nothing vId))
              (PyTernary cond (PyTuple [ PyInt 1, val ]) (PyTuple [ PyInt 0 ]))
          ),
        Just ifStmt@(PyIf _ _ _)
          | not (usedInTail (identToString vId) (Array.drop (i + 2) arr))
          , Just fusedIf <- fuseMaybeIfStmt vId cond val ifStmt ->
              go (i + 2) (Array.snoc acc fusedIf) arr
        Just
          ( PyAssign (PyVar (Qualified Nothing vId))
              (PyTernary cond (PyTuple [ PyInt 1, val ]) (PyTuple [ PyInt 0 ]))
          ),
        Just if1@(PyIf _ _ [])
          | Just if2@(PyIf _ _ []) <- Array.index arr (i + 2)
          , Just failS <- Array.index arr (i + 3)
          , isFailStmt failS
          , not (usedInTail (identToString vId) (Array.drop (i + 4) arr))
          , Just fusedIf <- fuseMaybeFlatIfs vId cond val if1 if2 ->
              go (i + 4) (Array.snoc acc fusedIf) arr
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
    if mentionsExpr key nothingExpr || not (isPureMaybeVal val) then Nothing
    else if countRawVar key justExpr == 1 && countPayloadUse vId justExpr == 1 then
      if readsHeap val && hasCallOrLambda justExpr then Nothing
      else Just (PyTernary cond (replacePayload vId val justExpr) nothingExpr)
    else if countRawVar key justExpr == 0 then
      if readsHeap val then Nothing
      else Just (PyTernary cond justExpr nothingExpr)
    else Nothing

-- | True if evaluating `expr` reads mutable heap state (`PyIndex` or `PyAttr`).
readsHeap :: PyExpr -> Boolean
readsHeap = go
  where
  go = case _ of
    PyIndex _ _ -> true
    PyAttr _ _ -> true
    PyList xs -> Array.any go xs
    PyTuple xs -> Array.any go xs
    PyDict ps -> Array.any (\(Tuple _ v) -> go v) ps
    PyDictUpdate b ps -> go b || Array.any (\(Tuple _ v) -> go v) ps
    PyCall f xs -> go f || Array.any go xs
    PyRuntimeCall _ xs -> Array.any go xs
    PyLambda _ b -> go b
    PyUnary _ e -> go e
    PyBinary _ a b -> go a || go b
    PyTernary c t f -> go c || go t || go f
    PyTypeIs e _ -> go e
    _ -> false

-- | True if `expr` contains a call (potentially mutating heap) or a lambda
-- | (which would defer a substituted heap read until later invocation).
hasCallOrLambda :: PyExpr -> Boolean
hasCallOrLambda = go
  where
  go = case _ of
    PyCall _ _ -> true
    PyRuntimeCall _ _ -> true
    PyLambda _ _ -> true
    PyList xs -> Array.any go xs
    PyTuple xs -> Array.any go xs
    PyDict ps -> Array.any (\(Tuple _ v) -> go v) ps
    PyDictUpdate b ps -> go b || Array.any (\(Tuple _ v) -> go v) ps
    PyAttr e _ -> go e
    PyIndex a i -> go a || go i
    PyUnary _ e -> go e
    PyBinary _ a b -> go a || go b
    PyTernary c t f -> go c || go t || go f
    PyTypeIs e _ -> go e
    _ -> false

-- | Conservative purity check: ensure `val` has no calls/side effects (e.g.
-- | `arr.pop()`) before dropping it or moving it across sibling expressions.
isPureMaybeVal :: PyExpr -> Boolean
isPureMaybeVal = go
  where
  go = case _ of
    PyCall _ _ -> false
    PyRuntimeCall _ _ -> false
    PyList xs -> Array.all go xs
    PyTuple xs -> Array.all go xs
    PyDict ps -> Array.all (\(Tuple _ v) -> go v) ps
    PyDictUpdate b ps -> go b && Array.all (\(Tuple _ v) -> go v) ps
    PyAttr e _ -> go e
    PyIndex a i -> go a && go i
    PyUnary _ e -> go e
    PyBinary _ a b -> go a && go b
    PyTernary c t f -> go c && go t && go f
    PyTypeIs e _ -> go e
    _ -> true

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

-- | Fuse statement-level `if v[0] == 0: ... elif v[0] == 1: ... else: fail()`
-- | (or swapped order / 2-arm `if v[0] == 1: ... else: ...`) directly onto `cond`.
fuseMaybeIfStmt :: PyIdent -> PyExpr -> PyExpr -> PyStmt -> Maybe PyStmt
fuseMaybeIfStmt vId cond val = case _ of
  PyIf (PyBinary PyEq (PyIndex (PyVar (Qualified Nothing v1)) (PyInt 0)) (PyInt 0))
    nothingStmts
    [ PyIf (PyBinary PyEq (PyIndex (PyVar (Qualified Nothing v2)) (PyInt 0)) (PyInt 1))
        justStmts
        [ failS ]
    ]
    | v1 == vId && v2 == vId && isFailStmt failS -> finishMaybeIf vId cond val nothingStmts
        justStmts
  PyIf (PyBinary PyEq (PyIndex (PyVar (Qualified Nothing v1)) (PyInt 0)) (PyInt 1))
    justStmts
    [ PyIf (PyBinary PyEq (PyIndex (PyVar (Qualified Nothing v2)) (PyInt 0)) (PyInt 0))
        nothingStmts
        [ failS ]
    ]
    | v1 == vId && v2 == vId && isFailStmt failS -> finishMaybeIf vId cond val nothingStmts
        justStmts
  PyIf (PyBinary PyEq (PyIndex (PyVar (Qualified Nothing v1)) (PyInt 0)) (PyInt 1))
    justStmts
    nothingStmts
    | v1 == vId -> finishMaybeIf vId cond val nothingStmts justStmts
  PyIf (PyBinary PyEq (PyIndex (PyVar (Qualified Nothing v1)) (PyInt 0)) (PyInt 0))
    nothingStmts
    justStmts
    | v1 == vId -> finishMaybeIf vId cond val nothingStmts justStmts
  _ -> Nothing

fuseMaybeFlatIfs :: PyIdent -> PyExpr -> PyExpr -> PyStmt -> PyStmt -> Maybe PyStmt
fuseMaybeFlatIfs vId cond val s1 s2 = case s1, s2 of
  PyIf (PyBinary PyEq (PyIndex (PyVar (Qualified Nothing v1)) (PyInt 0)) (PyInt 0)) nothingStmts [],
  PyIf (PyBinary PyEq (PyIndex (PyVar (Qualified Nothing v2)) (PyInt 0)) (PyInt 1)) justStmts []
    | v1 == vId && v2 == vId -> finishMaybeIf vId cond val nothingStmts justStmts
  PyIf (PyBinary PyEq (PyIndex (PyVar (Qualified Nothing v1)) (PyInt 0)) (PyInt 1)) justStmts [],
  PyIf (PyBinary PyEq (PyIndex (PyVar (Qualified Nothing v2)) (PyInt 0)) (PyInt 0)) nothingStmts []
    | v1 == vId && v2 == vId -> finishMaybeIf vId cond val nothingStmts justStmts
  _, _ -> Nothing

isFailStmt :: PyStmt -> Boolean
isFailStmt = case _ of
  PyExprStmt (PyRuntimeCall _ _) -> true
  PyReturn (Just (PyRuntimeCall _ _)) -> true
  PyAssign _ (PyRuntimeCall _ _) -> true
  _ -> false

finishMaybeIf :: PyIdent -> PyExpr -> PyExpr -> Array PyStmt -> Array PyStmt -> Maybe PyStmt
finishMaybeIf vId cond val nothingStmts justStmts =
  let
    key = identToString vId
  in
    if usedInTail key nothingStmts then Nothing
    else
      let
        rawCount = countRawStmts key justStmts
        payloadCount = countPayloadStmts vId justStmts
      in
        if rawCount == 0 then
          let
            justStmts' =
              if isPureMaybeVal val && not (readsHeap val) then justStmts
              else Array.cons (PyExprStmt val) justStmts
          in
            Just (PyIf cond justStmts' nothingStmts)
        else if rawCount == payloadCount then
          let
            justStmts' = Array.cons (PyAssign (PyVar (Qualified Nothing vId)) val)
              (replacePayloadStmts vId (PyVar (Qualified Nothing vId)) justStmts)
          in
            Just (PyIf cond justStmts' nothingStmts)
        else Nothing

countRawStmts :: String -> Array PyStmt -> Int
countRawStmts key = foldl (\a s -> a + goStmt s) 0
  where
  goStmt = case _ of
    PyDef d -> countRawStmts key d.body
    PyAssign l r -> countRawVar key l + countRawVar key r
    PyReturn (Just e) -> countRawVar key e
    PyExprStmt e -> countRawVar key e
    PyIf c t f -> countRawVar key c + countRawStmts key t + countRawStmts key f
    PyWhile c b -> countRawVar key c + countRawStmts key b
    PyForRange _ lo hi b -> countRawVar key lo + countRawVar key hi + countRawStmts key b
    PyForIn _ it b -> countRawVar key it + countRawStmts key b
    PyRaise e -> countRawVar key e
    _ -> 0

countPayloadStmts :: PyIdent -> Array PyStmt -> Int
countPayloadStmts vId = foldl (\a s -> a + goStmt s) 0
  where
  goStmt = case _ of
    PyDef d -> countPayloadStmts vId d.body
    PyAssign l r -> countPayloadUse vId l + countPayloadUse vId r
    PyReturn (Just e) -> countPayloadUse vId e
    PyExprStmt e -> countPayloadUse vId e
    PyIf c t f -> countPayloadUse vId c + countPayloadStmts vId t + countPayloadStmts vId f
    PyWhile c b -> countPayloadUse vId c + countPayloadStmts vId b
    PyForRange _ lo hi b -> countPayloadUse vId lo + countPayloadUse vId hi + countPayloadStmts vId
      b
    PyForIn _ it b -> countPayloadUse vId it + countPayloadStmts vId b
    PyRaise e -> countPayloadUse vId e
    _ -> 0

replacePayloadStmts :: PyIdent -> PyExpr -> Array PyStmt -> Array PyStmt
replacePayloadStmts vId repl = map goStmt
  where
  goStmt = case _ of
    PyDef d -> PyDef (d { body = replacePayloadStmts vId repl d.body })
    PyAssign l r -> PyAssign (replacePayload vId repl l) (replacePayload vId repl r)
    PyReturn (Just e) -> PyReturn (Just (replacePayload vId repl e))
    PyExprStmt e -> PyExprStmt (replacePayload vId repl e)
    PyIf c t f ->
      PyIf (replacePayload vId repl c) (replacePayloadStmts vId repl t)
        (replacePayloadStmts vId repl f)
    PyWhile c b -> PyWhile (replacePayload vId repl c) (replacePayloadStmts vId repl b)
    PyForRange v lo hi b ->
      PyForRange v (replacePayload vId repl lo) (replacePayload vId repl hi)
        (replacePayloadStmts vId repl b)
    PyForIn v it b ->
      PyForIn v (replacePayload vId repl it) (replacePayloadStmts vId repl b)
    PyRaise e -> PyRaise (replacePayload vId repl e)
    other -> other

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
