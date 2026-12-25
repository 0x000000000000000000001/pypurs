-- | General local subscript CSE for immutable ADT/tuple field accesses inside
-- | Python functions (hoisting unconditionally evaluated `v[k]` reads reused
-- | across guards and branch bodies into fast local variables).
module Pypurs.PyPass.SubscriptCse
  ( optimizeModule
  ) where

import Prelude

import Data.Array as Array
import Data.Foldable (foldl)
import Data.Maybe (Maybe(..))
import Data.Set (Set)
import Data.Set as Set
import Data.Tuple (Tuple(..))
import Pypurs.PyAst (PyBinaryOp(..), PyExpr(..), PyIdent(..), PyModule, PyStmt(..), identToString)
import PureScript.Backend.Optimizer.CoreFn (Qualified(..))

type CseState =
  { nextId :: Int
  , used :: Set String
  , mutated :: Set String
  }

type SubTarget = { varKey :: String, idx :: Int }

optimizeModule :: PyModule -> PyModule
optimizeModule mod = mod { decls = map optTopStmt mod.decls }

optTopStmt :: PyStmt -> PyStmt
optTopStmt = case _ of
  PyDef d -> optDef d
  PyIf c t f -> PyIf c (map optTopStmt t) (map optTopStmt f)
  PyWhile c b -> PyWhile c (map optTopStmt b)
  PyForRange v lo hi b -> PyForRange v lo hi (map optTopStmt b)
  PyForIn v it b -> PyForIn v it (map optTopStmt b)
  other -> other

optDef :: { name :: PyIdent, params :: Array PyIdent, body :: Array PyStmt } -> PyStmt
optDef d =
  let
    used0 = collectStmtNames Set.empty (PyDef d)
    mutated0 = collectMutatedStmts Set.empty d.body
    res = optStmts { nextId: 0, used: used0, mutated: mutated0 } d.body
  in
    PyDef (d { body = res.stmts })

optStmts :: CseState -> Array PyStmt -> { stmts :: Array PyStmt, st :: CseState }
optStmts st0 = foldl step { stmts: [], st: st0 }
  where
  step acc stmt =
    let
      r = optStmt acc.st stmt
    in
      { stmts: acc.stmts <> r.stmts, st: r.st }

optStmt :: CseState -> PyStmt -> { stmts :: Array PyStmt, st :: CseState }
optStmt st = case _ of
  PyDef d -> { stmts: [ optDef d ], st }
  PyIf c t f -> optIf st c t f
  PyReturn (Just e) -> optExprStmt st e (PyReturn <<< Just)
  PyAssign lhs rhs -> optExprStmt st rhs (PyAssign lhs)
  PyWhile c b ->
    let
      rb = optStmts st b
    in
      { stmts: [ PyWhile c rb.stmts ], st: rb.st }
  PyForRange v lo hi b ->
    let
      rb = optStmts st b
    in
      { stmts: [ PyForRange v lo hi rb.stmts ], st: rb.st }
  PyForIn v it b ->
    let
      rb = optStmts st b
    in
      { stmts: [ PyForIn v it rb.stmts ], st: rb.st }
  other -> { stmts: [ other ], st }

-- | If an `if` guard unconditionally evaluates `v[k]` (`k >= 1`, `v` immutable)
-- | and `v[k]` is referenced at least twice across the `if` statement, hoist
-- | `_cseN = v[k]` immediately before the `if` and substitute.
optIf
  :: CseState -> PyExpr -> Array PyStmt -> Array PyStmt -> { stmts :: Array PyStmt, st :: CseState }
optIf st0 cond thenStmts elseStmts
  | st0.nextId >= 6 || blockHasMutation thenStmts || blockHasMutation elseStmts =
      let
        rt = optStmts st0 thenStmts
        rf = optStmts rt.st elseStmts
      in
        { stmts: [ PyIf cond rt.stmts rf.stmts ], st: rf.st }
  | otherwise =
      let
        cands = collectUncondSubscripts st0.mutated cond
      in
        case
          findBestCandidate cands
            ( \tgt -> countSubExpr tgt cond + countSubStmts tgt thenStmts + countSubStmts tgt
                elseStmts
            )
          of
          Just tgt ->
            let
              Tuple tmpId st1 = allocTemp st0
              tmpVar = PyVar (Qualified Nothing tmpId)
              subExpr = PyIndex (PyVar (Qualified Nothing (PyGenIdent tgt.varKey))) (PyInt tgt.idx)
              cond' = replaceSubExpr tgt tmpVar cond
              then' = replaceSubStmts tgt tmpVar thenStmts
              else' = replaceSubStmts tgt tmpVar elseStmts
              rec = optIf st1 cond' then' else'
            in
              { stmts: Array.cons (PyAssign tmpVar subExpr) rec.stmts, st: rec.st }
          Nothing ->
            let
              rt = optStmts st0 thenStmts
              rf = optStmts rt.st elseStmts
            in
              { stmts: [ PyIf cond rt.stmts rf.stmts ], st: rf.st }

optExprStmt
  :: CseState -> PyExpr -> (PyExpr -> PyStmt) -> { stmts :: Array PyStmt, st :: CseState }
optExprStmt st0 expr wrap
  | st0.nextId >= 6 = { stmts: [ wrap expr ], st: st0 }
  | otherwise =
      let
        cands = collectUncondSubscripts st0.mutated expr
      in
        case findBestCandidate cands (\tgt -> countSubExpr tgt expr) of
          Just tgt ->
            let
              Tuple tmpId st1 = allocTemp st0
              tmpVar = PyVar (Qualified Nothing tmpId)
              subExpr = PyIndex (PyVar (Qualified Nothing (PyGenIdent tgt.varKey))) (PyInt tgt.idx)
              expr' = replaceSubExpr tgt tmpVar expr
              rec = optExprStmt st1 expr' wrap
            in
              { stmts: Array.cons (PyAssign tmpVar subExpr) rec.stmts, st: rec.st }
          Nothing -> { stmts: [ wrap expr ], st: st0 }

findBestCandidate :: Array SubTarget -> (SubTarget -> Int) -> Maybe SubTarget
findBestCandidate cands score =
  (foldl step Nothing cands) <#> _.tgt
  where
  step best tgt =
    let
      n = score tgt
    in
      if n < 3 then best
      else case best of
        Nothing -> Just { tgt, n }
        Just cur -> if n > cur.n then Just { tgt, n } else best

-- | Collect `v[k]` (`k >= 1`) that are guaranteed to execute unconditionally
-- | before any short-circuit boundary (`and`, `or`, ternary branches, lambdas).
collectUncondSubscripts :: Set String -> PyExpr -> Array SubTarget
collectUncondSubscripts mutated = go []
  where
  go acc = case _ of
    PyIndex (PyVar (Qualified Nothing id_)) (PyInt k)
      | k >= 1 && not (Set.member (identToString id_) mutated) ->
          Array.snoc acc { varKey: identToString id_, idx: k }
    PyIndex a i -> go (go acc a) i
    PyBinary PyAnd a _ -> go acc a
    PyBinary PyOr a _ -> go acc a
    PyBinary _ a b -> go (go acc a) b
    PyUnary _ e -> go acc e
    PyTernary c _ _ -> go acc c
    PyList xs -> foldl go acc xs
    PyTuple xs -> foldl go acc xs
    PyDict ps -> foldl (\a (Tuple _ e) -> go a e) acc ps
    PyDictUpdate b ps -> foldl (\a (Tuple _ e) -> go a e) (go acc b) ps
    PyAttr e _ -> go acc e
    PyCall f xs -> foldl go (go acc f) xs
    PyRuntimeCall _ xs -> foldl go acc xs
    PyTypeIs e _ -> go acc e
    _ -> acc

countSubStmts :: SubTarget -> Array PyStmt -> Int
countSubStmts tgt = foldl (\a s -> a + go s) 0
  where
  go = case _ of
    PyDef d -> countSubStmts tgt d.body
    PyAssign l r -> countSubExpr tgt l + countSubExpr tgt r
    PyReturn (Just e) -> countSubExpr tgt e
    PyExprStmt e -> countSubExpr tgt e
    PyIf c t f -> countSubExpr tgt c + countSubStmts tgt t + countSubStmts tgt f
    PyWhile c b -> countSubExpr tgt c + countSubStmts tgt b
    PyForRange _ lo hi b -> countSubExpr tgt lo + countSubExpr tgt hi + countSubStmts tgt b
    PyForIn _ it b -> countSubExpr tgt it + countSubStmts tgt b
    PyRaise e -> countSubExpr tgt e
    _ -> 0

countSubExpr :: SubTarget -> PyExpr -> Int
countSubExpr tgt = go
  where
  go = case _ of
    PyIndex (PyVar (Qualified Nothing id_)) (PyInt k)
      | identToString id_ == tgt.varKey && k == tgt.idx -> 1
    PyList xs -> foldl (\a x -> a + go x) 0 xs
    PyTuple xs -> foldl (\a x -> a + go x) 0 xs
    PyDict ps -> foldl (\a (Tuple _ x) -> a + go x) 0 ps
    PyDictUpdate b ps -> foldl (\a (Tuple _ x) -> a + go x) (go b) ps
    PyAttr e _ -> go e
    PyIndex a i -> go a + go i
    PyCall f xs -> foldl (\a x -> a + go x) (go f) xs
    PyRuntimeCall _ xs -> foldl (\a x -> a + go x) 0 xs
    PyLambda ps b ->
      if Array.any (\p -> identToString p == tgt.varKey) ps then 0 else go b
    PyUnary _ e -> go e
    PyBinary _ a b -> go a + go b
    PyTernary c t f -> go c + go t + go f
    PyTypeIs e _ -> go e
    _ -> 0

replaceSubStmts :: SubTarget -> PyExpr -> Array PyStmt -> Array PyStmt
replaceSubStmts tgt repl = map go
  where
  go = case _ of
    PyDef d ->
      if Array.any (\p -> identToString p == tgt.varKey) d.params then PyDef d
      else PyDef (d { body = replaceSubStmts tgt repl d.body })
    PyAssign l r -> PyAssign (replaceSubExpr tgt repl l) (replaceSubExpr tgt repl r)
    PyReturn (Just e) -> PyReturn (Just (replaceSubExpr tgt repl e))
    PyExprStmt e -> PyExprStmt (replaceSubExpr tgt repl e)
    PyIf c t f ->
      PyIf (replaceSubExpr tgt repl c) (replaceSubStmts tgt repl t) (replaceSubStmts tgt repl f)
    PyWhile c b -> PyWhile (replaceSubExpr tgt repl c) (replaceSubStmts tgt repl b)
    PyForRange v lo hi b ->
      PyForRange v (replaceSubExpr tgt repl lo) (replaceSubExpr tgt repl hi)
        (replaceSubStmts tgt repl b)
    PyForIn v it b -> PyForIn v (replaceSubExpr tgt repl it) (replaceSubStmts tgt repl b)
    PyRaise e -> PyRaise (replaceSubExpr tgt repl e)
    other -> other

replaceSubExpr :: SubTarget -> PyExpr -> PyExpr -> PyExpr
replaceSubExpr tgt repl = go
  where
  go = case _ of
    PyIndex (PyVar (Qualified Nothing id_)) (PyInt k)
      | identToString id_ == tgt.varKey && k == tgt.idx -> repl
    PyList xs -> PyList (map go xs)
    PyTuple xs -> PyTuple (map go xs)
    PyDict ps -> PyDict (map (\(Tuple k v) -> Tuple k (go v)) ps)
    PyDictUpdate b ps -> PyDictUpdate (go b) (map (\(Tuple k v) -> Tuple k (go v)) ps)
    PyAttr e f -> PyAttr (go e) f
    PyIndex a i -> PyIndex (go a) (go i)
    PyCall f xs -> PyCall (go f) (map go xs)
    PyRuntimeCall h xs -> PyRuntimeCall h (map go xs)
    PyLambda ps b ->
      if Array.any (\p -> identToString p == tgt.varKey) ps then PyLambda ps b
      else PyLambda ps (go b)
    PyUnary op e -> PyUnary op (go e)
    PyBinary op a b -> PyBinary op (go a) (go b)
    PyTernary c t f -> PyTernary (go c) (go t) (go f)
    PyTypeIs e q -> PyTypeIs (go e) q
    other -> other

blockHasMutation :: Array PyStmt -> Boolean
blockHasMutation = Array.any checkStmt
  where
  checkStmt = case _ of
    PyAssign (PyIndex _ _) _ -> true
    PyAssign (PyAttr _ _) _ -> true
    PyAssign _ r -> checkExpr r
    PyExprStmt e -> checkExpr e
    PyReturn (Just e) -> checkExpr e
    PyIf c t f -> checkExpr c || blockHasMutation t || blockHasMutation f
    PyWhile c b -> checkExpr c || blockHasMutation b
    PyForRange _ lo hi b -> checkExpr lo || checkExpr hi || blockHasMutation b
    PyForIn _ it b -> checkExpr it || blockHasMutation b
    _ -> false
  checkExpr = case _ of
    PyCall (PyAttr _ _) _ -> true
    PyCall _ [] -> true
    PyCall f xs -> checkExpr f || Array.any checkExpr xs
    PyRuntimeCall _ xs -> Array.any checkExpr xs
    PyList xs -> Array.any checkExpr xs
    PyTuple xs -> Array.any checkExpr xs
    PyDict ps -> Array.any (\(Tuple _ v) -> checkExpr v) ps
    PyDictUpdate b ps -> checkExpr b || Array.any (\(Tuple _ v) -> checkExpr v) ps
    PyUnary _ e -> checkExpr e
    PyBinary _ a b -> checkExpr a || checkExpr b
    PyTernary c t f -> checkExpr c || checkExpr t || checkExpr f
    _ -> false

-- | Collect every variable that is reassigned, bound in a loop, or mutated via
-- | subscript/method call anywhere in a function body.
collectMutatedStmts :: Set String -> Array PyStmt -> Set String
collectMutatedStmts acc stmts = foldl collectMutatedStmt acc stmts

collectMutatedStmt :: Set String -> PyStmt -> Set String
collectMutatedStmt acc = case _ of
  PyDef d -> collectMutatedStmts (Set.insert (identToString d.name) acc) d.body
  PyAssign lhs rhs -> collectMutatedExpr (collectLhs acc lhs) rhs
  PyReturn (Just e) -> collectMutatedExpr acc e
  PyExprStmt e -> collectMutatedExpr acc e
  PyIf c t f -> collectMutatedStmts (collectMutatedStmts (collectMutatedExpr acc c) t) f
  PyWhile c b -> collectMutatedStmts (collectMutatedExpr acc c) b
  PyForRange v lo hi b ->
    collectMutatedStmts
      (collectMutatedExpr (collectMutatedExpr (Set.insert (identToString v) acc) lo) hi)
      b
  PyForIn v it b ->
    collectMutatedStmts (collectMutatedExpr (Set.insert (identToString v) acc) it) b
  PyRaise e -> collectMutatedExpr acc e
  PyNonlocal ids -> foldl (\a id_ -> Set.insert (identToString id_) a) acc ids
  _ -> acc
  where
  collectLhs a = case _ of
    PyVar (Qualified Nothing id_) -> Set.insert (identToString id_) a
    PyTuple xs -> foldl collectLhs a xs
    PyIndex base _ -> collectRoot a base
    PyAttr base _ -> collectRoot a base
    _ -> a
  collectRoot a = case _ of
    PyVar (Qualified Nothing id_) -> Set.insert (identToString id_) a
    PyIndex base _ -> collectRoot a base
    PyAttr base _ -> collectRoot a base
    _ -> a

collectMutatedExpr :: Set String -> PyExpr -> Set String
collectMutatedExpr acc = case _ of
  PyCall (PyAttr (PyVar (Qualified Nothing id_)) _) args ->
    foldl collectMutatedExpr (Set.insert (identToString id_) acc) args
  PyCall f args -> foldl collectMutatedExpr (collectMutatedExpr acc f) args
  PyRuntimeCall _ args -> foldl collectMutatedExpr acc args
  PyList xs -> foldl collectMutatedExpr acc xs
  PyTuple xs -> foldl collectMutatedExpr acc xs
  PyDict ps -> foldl (\a (Tuple _ e) -> collectMutatedExpr a e) acc ps
  PyDictUpdate b ps -> foldl (\a (Tuple _ e) -> collectMutatedExpr a e) (collectMutatedExpr acc b)
    ps
  PyAttr e _ -> collectMutatedExpr acc e
  PyIndex a i -> collectMutatedExpr (collectMutatedExpr acc a) i
  PyLambda _ b -> collectMutatedExpr acc b
  PyUnary _ e -> collectMutatedExpr acc e
  PyBinary _ a b -> collectMutatedExpr (collectMutatedExpr acc a) b
  PyTernary c t f -> collectMutatedExpr (collectMutatedExpr (collectMutatedExpr acc c) t) f
  PyTypeIs e _ -> collectMutatedExpr acc e
  _ -> acc

allocTemp :: CseState -> Tuple PyIdent CseState
allocTemp st = go st.nextId
  where
  go n =
    let
      name = "_cse" <> show n
    in
      if Set.member name st.used then go (n + 1)
      else Tuple (PyGenIdent name) (st { nextId = n + 1, used = Set.insert name st.used })

collectStmtNames :: Set String -> PyStmt -> Set String
collectStmtNames acc = case _ of
  PyDef d ->
    foldl collectStmtNames
      ( foldl (\a p -> Set.insert (identToString p) a) (Set.insert (identToString d.name) acc)
          d.params
      )
      d.body
  PyAssign l r -> collectExprNames (collectExprNames acc l) r
  PyReturn (Just e) -> collectExprNames acc e
  PyExprStmt e -> collectExprNames acc e
  PyIf c t f -> foldl collectStmtNames (foldl collectStmtNames (collectExprNames acc c) t) f
  PyWhile c b -> foldl collectStmtNames (collectExprNames acc c) b
  PyForRange v lo hi b ->
    foldl collectStmtNames
      (collectExprNames (collectExprNames (Set.insert (identToString v) acc) lo) hi)
      b
  PyForIn v it b ->
    foldl collectStmtNames (collectExprNames (Set.insert (identToString v) acc) it) b
  PyRaise e -> collectExprNames acc e
  _ -> acc

collectExprNames :: Set String -> PyExpr -> Set String
collectExprNames acc = case _ of
  PyVar (Qualified Nothing id_) -> Set.insert (identToString id_) acc
  PyList xs -> foldl collectExprNames acc xs
  PyTuple xs -> foldl collectExprNames acc xs
  PyDict ps -> foldl (\a (Tuple _ e) -> collectExprNames a e) acc ps
  PyDictUpdate b ps -> foldl (\a (Tuple _ e) -> collectExprNames a e) (collectExprNames acc b) ps
  PyAttr e _ -> collectExprNames acc e
  PyIndex a i -> collectExprNames (collectExprNames acc a) i
  PyCall f xs -> foldl collectExprNames (collectExprNames acc f) xs
  PyRuntimeCall _ xs -> foldl collectExprNames acc xs
  PyLambda ps b -> foldl (\a p -> Set.insert (identToString p) a) (collectExprNames acc b) ps
  PyUnary _ e -> collectExprNames acc e
  PyBinary _ a b -> collectExprNames (collectExprNames acc a) b
  PyTernary c t f -> collectExprNames (collectExprNames (collectExprNames acc c) t) f
  PyTypeIs e _ -> collectExprNames acc e
  _ -> acc
