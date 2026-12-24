-- | Pure Python AST cleanup pass: strips redundant trailing `continue` in `while`
-- | loops and drops unused local pure `lambda`/`def` bindings inside functions.
module Pypurs.PyPass.DeadLocal
  ( cleanModule
  ) where

import Prelude

import Data.Array as Array
import Data.Foldable (foldl)
import Data.Maybe (Maybe(..))
import Data.Set (Set)
import Data.Set as Set
import Data.Tuple (Tuple(..))
import Pypurs.PyAst (PyExpr(..), PyModule, PyStmt(..), identToString)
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
    recursed = map cleanInnerStmt stmts0
    -- Remove unused local pure lambda assignments and unused local defs in one pass
    used = collectRefsInBlock recursed
    filtered = Array.filter (keepStmt used) recursed
  in
    if Array.null filtered then [ PyPass ] else filtered

cleanInnerStmt :: PyStmt -> PyStmt
cleanInnerStmt = case _ of
  PyDef d -> PyDef (d { body = cleanBlock d.body })
  PyIf c t f -> PyIf c (cleanBranch t) (cleanBranch f)
  PyWhile c b -> PyWhile c (stripTrailingContinue (cleanBranch b))
  PyForRange v lo hi b -> PyForRange v lo hi (cleanBranch b)
  PyForIn v it b -> PyForIn v it (cleanBranch b)
  other -> other

cleanBranch :: Array PyStmt -> Array PyStmt
cleanBranch stmts =
  if Array.null stmts then []
  else map cleanInnerStmt stmts

stripTrailingContinue :: Array PyStmt -> Array PyStmt
stripTrailingContinue stmts = case Array.unsnoc stmts of
  Just { init, last: PyContinue } | not (Array.null init) -> init
  _ -> stmts

keepStmt :: Set String -> PyStmt -> Boolean
keepStmt used = case _ of
  PyAssign (PyVar (Qualified Nothing id_)) (PyLambda _ _) ->
    Set.member (identToString id_) used
  PyDef d ->
    Set.member (identToString d.name) used
  _ -> true

-- | Collect every identifier read anywhere in a statement list, excluding the
-- | LHS of a dead-candidate `x = lambda ...` or self-recursion inside a dead-candidate `def`.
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
