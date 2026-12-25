-- | Pure Python AST cleanup pass: compacts acyclic/invariant TCO tuple
-- | assignments, strips redundant trailing `continue` in `while` loops, and
-- | drops unused local pure/trivial bindings inside functions.
module Pypurs.PyPass.DeadLocal
  ( cleanModule
  ) where

import Prelude

import Data.Array as Array
import Data.Foldable (all, foldl)
import Data.Maybe (Maybe(..))
import Data.Set (Set)
import Data.Set as Set
import Data.Tuple (Tuple(..), fst, snd)
import Pypurs.PyAst (PyExpr(..), PyIdent, PyModule, PyStmt(..), identToString)
import PureScript.Backend.Optimizer.CoreFn (Qualified(..))

cleanModule :: PyModule -> PyModule
cleanModule mod = mod { decls = map cleanTopStmt mod.decls }

cleanTopStmt :: PyStmt -> PyStmt
cleanTopStmt = case _ of
  PyDef d -> PyDef (d { body = cleanBlock d.body })
  PyIf c t f -> PyIf c (map cleanTopStmt t) (map cleanTopStmt f)
  PyWhile c b -> PyWhile c (stripTrailingContinue (map cleanTopStmt b))
  PyForRange v lo hi b -> PyForRange v lo hi (map cleanTopStmt b)
  PyForIn v it b -> PyForIn v it (map cleanTopStmt b)
  other -> other

cleanBlock :: Array PyStmt -> Array PyStmt
cleanBlock stmts0 =
  let
    compacted = Array.concatMap cleanInnerStmt stmts0
    pass1 = dropUnusedInBlock compacted
    pass2 = dropUnusedInBlock pass1
  in
    if Array.null pass2 then [ PyPass ] else pass2

dropUnusedInBlock :: Array PyStmt -> Array PyStmt
dropUnusedInBlock stmts =
  let
    used = collectRefsInBlock stmts
  in
    Array.mapMaybe (pruneStmt used) stmts

cleanInnerStmt :: PyStmt -> Array PyStmt
cleanInnerStmt = case _ of
  PyDef d -> [ PyDef (d { body = cleanBlock d.body }) ]
  PyAssign (PyTuple lhs) (PyTuple rhs) -> compactTupleAssign lhs rhs
  PyIf c t f -> [ PyIf c (cleanBranch t) (cleanBranch f) ]
  PyWhile c b -> [ PyWhile c (stripTrailingContinue (cleanBranch b)) ]
  PyForRange v lo hi b -> [ PyForRange v lo hi (cleanBranch b) ]
  PyForIn v it b -> [ PyForIn v it (cleanBranch b) ]
  other -> [ other ]

cleanBranch :: Array PyStmt -> Array PyStmt
cleanBranch stmts =
  if Array.null stmts then []
  else Array.concatMap cleanInnerStmt stmts

-- | Compact `(p0, p1, ...) = (e0, e1, ...)` by dropping invariant `p = p`
-- | assignments and splitting acyclic updates into direct local assignments.
compactTupleAssign :: Array PyExpr -> Array PyExpr -> Array PyStmt
compactTupleAssign lhs rhs
  | Array.length lhs /= Array.length rhs = [ PyAssign (PyTuple lhs) (PyTuple rhs) ]
  | otherwise = case extractLocalTargets lhs of
      Nothing -> [ PyAssign (PyTuple lhs) (PyTuple rhs) ]
      Just targetIds ->
        let
          allDistinct =
            Set.size (Set.fromFoldable (map identToString targetIds)) == Array.length targetIds
        in
          if not allDistinct then [ PyAssign (PyTuple lhs) (PyTuple rhs) ]
          else
            let
              changed = Array.filter (\(Tuple t e) -> not (isSameLocal t e))
                (Array.zip targetIds rhs)
            in
              case changed of
                [] -> []
                [ Tuple t e ] -> [ PyAssign (PyVar (Qualified Nothing t)) e ]
                ps ->
                  if isAcyclicSeq ps then
                    map (\(Tuple t e) -> PyAssign (PyVar (Qualified Nothing t)) e) ps
                  else if all (\p -> isPureReorderable (snd p)) ps then
                    topoEmitTuple ps
                  else
                    [ PyAssign
                        (PyTuple (map (PyVar <<< Qualified Nothing <<< fst) ps))
                        (PyTuple (map snd ps))
                    ]

extractLocalTargets :: Array PyExpr -> Maybe (Array PyIdent)
extractLocalTargets = go [] 0
  where
  n = Array.length
  go acc i arr
    | i >= n arr = Just acc
    | otherwise = case Array.index arr i of
        Just (PyVar (Qualified Nothing id_)) -> go (Array.snoc acc id_) (i + 1) arr
        _ -> Nothing

isSameLocal :: PyIdent -> PyExpr -> Boolean
isSameLocal id_ = case _ of
  PyVar (Qualified Nothing v) -> v == id_
  _ -> false

-- | True iff sequential execution `t0 = e0; t1 = e1; ...` never overwrites a
-- | target `ti` before a later expression `ej` (`j > i`) reads `ti`.
isAcyclicSeq :: Array (Tuple PyIdent PyExpr) -> Boolean
isAcyclicSeq pairs = go 0 Set.empty
  where
  len = Array.length pairs
  go i written
    | i >= len = true
    | otherwise = case Array.index pairs i of
        Nothing -> true
        Just (Tuple t e) ->
          let
            reads = collectExprRefs Set.empty e
          in
            if not (Set.isEmpty (Set.intersection written reads)) then false
            else go (i + 1) (Set.insert (identToString t) written)

-- | Peel acyclic pure assignments in topological order (writing a variable only
-- | after no other remaining RHS reads it), leaving at most a minimal swap cycle.
topoEmitTuple :: Array (Tuple PyIdent PyExpr) -> Array PyStmt
topoEmitTuple = go []
  where
  go acc remaining = case remaining of
    [] -> acc
    [ Tuple t e ] -> Array.snoc acc (PyAssign (PyVar (Qualified Nothing t)) e)
    _ -> case findFreeTarget remaining of
      Just idx -> case Array.index remaining idx of
        Just (Tuple t e) ->
          let
            rest = Array.deleteAt idx remaining
          in
            go (Array.snoc acc (PyAssign (PyVar (Qualified Nothing t)) e))
              ( case rest of
                  Just r -> r
                  Nothing -> []
              )
        Nothing -> emitTuple acc remaining
      Nothing -> emitTuple acc remaining
  emitTuple acc rem =
    Array.snoc acc
      ( PyAssign
          (PyTuple (map (PyVar <<< Qualified Nothing <<< fst) rem))
          (PyTuple (map snd rem))
      )

findFreeTarget :: Array (Tuple PyIdent PyExpr) -> Maybe Int
findFreeTarget pairs = go 0
  where
  len = Array.length pairs
  go i
    | i >= len = Nothing
    | otherwise = case Array.index pairs i of
        Just (Tuple t _) ->
          let
            tKey = identToString t
            readByOther = Array.any
              (\(Tuple t2 e2) -> t2 /= t && Set.member tKey (collectExprRefs Set.empty e2))
              pairs
          in
            if not readByOther then Just i else go (i + 1)
        Nothing -> Nothing

isPureReorderable :: PyExpr -> Boolean
isPureReorderable = go
  where
  go = case _ of
    PyCall _ _ -> false
    PyRuntimeCall _ _ -> false
    PyList xs -> all go xs
    PyTuple xs -> all go xs
    PyDict ps -> all (\(Tuple _ e) -> go e) ps
    PyDictUpdate b ps -> go b && all (\(Tuple _ e) -> go e) ps
    PyAttr e _ -> go e
    PyIndex a i -> go a && go i
    PyUnary _ e -> go e
    PyBinary _ a b -> go a && go b
    PyTernary c t f -> go c && go t && go f
    PyTypeIs e _ -> go e
    _ -> true

stripTrailingContinue :: Array PyStmt -> Array PyStmt
stripTrailingContinue stmts = case Array.unsnoc stmts of
  Just { init, last: PyContinue } | not (Array.null init) -> init
  _ -> stmts

pruneStmt :: Set String -> PyStmt -> Maybe PyStmt
pruneStmt used = case _ of
  PyExprStmt PyUnit -> Nothing
  PyAssign (PyVar (Qualified Nothing id_)) rhs
    | isDiscardableRhs rhs && not (Set.member (identToString id_) used) -> Nothing
  PyDef d | not (Set.member (identToString d.name) used) -> Nothing
  PyIf c t f ->
    let
      t' = Array.mapMaybe (pruneStmt used) t
      f' = Array.mapMaybe (pruneStmt used) f
    in
      if Array.null t' && Array.null f' && isDiscardableRhs c then Nothing
      else Just (PyIf c (if Array.null t' then [ PyPass ] else t') f')
  PyWhile c b ->
    let
      b' = Array.mapMaybe (pruneStmt used) b
    in
      Just (PyWhile c (if Array.null b' then [ PyPass ] else b'))
  PyForRange v lo hi b ->
    let
      b' = Array.mapMaybe (pruneStmt used) b
    in
      Just (PyForRange v lo hi (if Array.null b' then [ PyPass ] else b'))
  PyForIn v it b ->
    let
      b' = Array.mapMaybe (pruneStmt used) b
    in
      Just (PyForIn v it (if Array.null b' then [ PyPass ] else b'))
  other -> Just other

isDiscardableRhs :: PyExpr -> Boolean
isDiscardableRhs = case _ of
  PyUnit -> true
  PyNone -> true
  PyBool _ -> true
  PyInt _ -> true
  PyFloat _ -> true
  PyStr _ -> true
  PyVar (Qualified Nothing _) -> true
  PyLambda _ _ -> true
  _ -> false

-- | Collect every identifier read anywhere in a statement list, excluding the
-- | LHS of a dead-candidate assignment or self-recursion inside a dead-candidate `def`.
collectRefsInBlock :: Array PyStmt -> Set String
collectRefsInBlock = foldl step Set.empty
  where
  step acc = case _ of
    PyAssign (PyVar (Qualified Nothing id_)) rhs ->
      Set.union acc (Set.delete (identToString id_) (collectExprRefs Set.empty rhs))
    PyDef d ->
      let
        selfKey = identToString d.name
        bodyRefs = Set.delete selfKey (collectStmtsRefs Set.empty d.body)
      in
        Set.union acc bodyRefs
    PyIf c t f ->
      collectRefsInBlock (Array.snoc (t <> f) (PyExprStmt c)) `Set.union` acc
    PyWhile c b ->
      collectRefsInBlock (Array.snoc b (PyExprStmt c)) `Set.union` acc
    PyForRange _ lo hi b ->
      collectRefsInBlock (b <> [ PyExprStmt lo, PyExprStmt hi ]) `Set.union` acc
    PyForIn _ it b ->
      collectRefsInBlock (Array.snoc b (PyExprStmt it)) `Set.union` acc
    stmt -> collectStmtRefs acc stmt

collectStmtsRefs :: Set String -> Array PyStmt -> Set String
collectStmtsRefs acc stmts = foldl collectStmtRefs acc stmts

collectStmtRefs :: Set String -> PyStmt -> Set String
collectStmtRefs acc = case _ of
  PyDef d -> collectStmtsRefs acc d.body
  PyAssign lhs rhs ->
    let
      a1 = collectExprRefs acc rhs
    in
      case lhs of
        PyVar (Qualified Nothing _) -> a1
        PyTuple _ -> a1
        _ -> collectExprRefs a1 lhs
  PyReturn (Just e) -> collectExprRefs acc e
  PyExprStmt e -> collectExprRefs acc e
  PyIf c t f -> collectStmtsRefs (collectStmtsRefs (collectExprRefs acc c) t) f
  PyWhile c b -> collectStmtsRefs (collectExprRefs acc c) b
  PyForRange _ lo hi b -> collectStmtsRefs (collectExprRefs (collectExprRefs acc lo) hi) b
  PyForIn _ it b -> collectStmtsRefs (collectExprRefs acc it) b
  PyRaise e -> collectExprRefs acc e
  _ -> acc

collectExprRefs :: Set String -> PyExpr -> Set String
collectExprRefs acc = case _ of
  PyVar (Qualified Nothing id_) -> Set.insert (identToString id_) acc
  PyList xs -> foldl collectExprRefs acc xs
  PyTuple xs -> foldl collectExprRefs acc xs
  PyDict pairs -> foldl (\a (Tuple _ e) -> collectExprRefs a e) acc pairs
  PyDictUpdate base pairs ->
    foldl (\a (Tuple _ e) -> collectExprRefs a e) (collectExprRefs acc base) pairs
  PyAttr e _ -> collectExprRefs acc e
  PyIndex e i -> collectExprRefs (collectExprRefs acc e) i
  PyCall f args -> foldl collectExprRefs (collectExprRefs acc f) args
  PyRuntimeCall _ args -> foldl collectExprRefs acc args
  PyLambda _ body -> collectExprRefs acc body
  PyUnary _ e -> collectExprRefs acc e
  PyBinary _ a b -> collectExprRefs (collectExprRefs acc a) b
  PyTernary c t f -> collectExprRefs (collectExprRefs (collectExprRefs acc c) t) f
  PyTypeIs e _ -> collectExprRefs acc e
  _ -> acc
