-- | Fuse inline 3-way `ord*Impl` comparisons (`lt if a < b else (eq if a == b else gt)`)
-- | with immediate `Ordering` tag dispatches (both `min`/`max` ternaries and
-- | statement-level 3-way `if`/`elif`/`else` chains).
module Pypurs.PyPass.Peephole.Compare
  ( fuseCompareBlock
  , eqAtom
  , mentionsVarStmt
  , mentionsVarExpr
  ) where

import Prelude

import Data.Array as Array
import Data.Foldable (all, any)
import Data.Map (Map)
import Data.Map as Map
import Data.Maybe (Maybe(..))
import Data.Tuple (Tuple(..))
import Pypurs.PyAst (PyBinaryOp(..), PyExpr(..), PyStmt(..), identToString)
import Pypurs.RuntimeNames as RN
import PureScript.Backend.Optimizer.CoreFn (Qualified(..))

type OrdTernary =
  { a :: PyExpr
  , b :: PyExpr
  , lt :: Int
  , eq_ :: Int
  , gt :: Int
  }

fuseCompareBlock :: Array PyStmt -> Array PyStmt
fuseCompareBlock = go 0
  where
  go i stmts
    | i + 1 >= Array.length stmts = stmts
    | otherwise = case tryFuseAt i stmts of
        Just next -> go i next
        Nothing -> go (i + 1) stmts

tryFuseAt :: Int -> Array PyStmt -> Maybe (Array PyStmt)
tryFuseAt i stmts = case Array.index stmts i of
  Just (PyAssign (PyVar (Qualified Nothing vId)) rhs)
    | Just ord <- matchOrdTernary rhs ->
        let
          vKey = identToString vId
          rest = Array.drop (i + 1) stmts
        in
          case tryFuseTernaryStmt vKey ord rest of
            Just { repl, dropCount } ->
              Just (Array.take i stmts <> [ repl ] <> Array.drop (i + 1 + dropCount) stmts)
            Nothing -> case tryFuseIfChain vKey ord rest of
              Just { repl, dropCount } ->
                Just (Array.take i stmts <> [ repl ] <> Array.drop (i + 1 + dropCount) stmts)
              Nothing -> Nothing
  _ -> Nothing

matchOrdTernary :: PyExpr -> Maybe OrdTernary
matchOrdTernary = case _ of
  PyTernary (PyBinary PyLt a b) (PyInt lt)
    (PyTernary (PyBinary PyEq a' b') (PyInt eq_) (PyInt gt))
    | eqAtom a a' && eqAtom b b' && lt /= eq_ && lt /= gt && eq_ /= gt ->
        Just { a, b, lt, eq_, gt }
  _ -> Nothing

tryFuseTernaryStmt
  :: String -> OrdTernary -> Array PyStmt -> Maybe { repl :: PyStmt, dropCount :: Int }
tryFuseTernaryStmt vKey ord rest = case Array.uncons rest of
  Just { head: PyAssign lhs expr, tail }
    | not (mentionsVarExpr vKey lhs)
    , not (any (mentionsVarStmt vKey) tail)
    , Just fused <- fuseTernaryExpr vKey ord expr ->
        Just { repl: PyAssign lhs fused, dropCount: 1 }
  Just { head: PyReturn (Just expr), tail }
    | not (any (mentionsVarStmt vKey) tail)
    , Just fused <- fuseTernaryExpr vKey ord expr ->
        Just { repl: PyReturn (Just fused), dropCount: 1 }
  _ -> Nothing

fuseTernaryExpr :: String -> OrdTernary -> PyExpr -> Maybe PyExpr
fuseTernaryExpr vKey ord expr = do
  m <- collectTernaryCases vKey Map.empty expr
  bLt <- Map.lookup ord.lt m
  bEq <- Map.lookup ord.eq_ m
  bGt <- Map.lookup ord.gt m
  if mentionsVarExpr vKey bLt || mentionsVarExpr vKey bEq || mentionsVarExpr vKey bGt then
    Nothing
  else if eqSimpleExpr bLt bEq then
    Just (PyTernary (PyBinary PyLte ord.a ord.b) bLt bGt)
  else if eqSimpleExpr bEq bGt then
    Just (PyTernary (PyBinary PyLt ord.a ord.b) bLt bGt)
  else
    Just
      ( PyTernary (PyBinary PyLt ord.a ord.b) bLt
          (PyTernary (PyBinary PyEq ord.a ord.b) bEq bGt)
      )

collectTernaryCases :: String -> Map Int PyExpr -> PyExpr -> Maybe (Map Int PyExpr)
collectTernaryCases vKey acc = case _ of
  PyTernary cond t f -> case matchTagEq vKey cond of
    Just tag ->
      let
        acc1 = if Map.member tag acc then acc else Map.insert tag t acc
      in
        collectTernaryCases vKey acc1 f
    Nothing -> Nothing
  PyRuntimeCall fn [] | fn == RN.failHelper -> Just acc
  other ->
    if Map.size acc == 2 then
      -- Fallback covers the third missing tag from `{0, 1, 2}` (or any 3rd tag via caller lookup).
      Just (insertMissingTag acc other)
    else
      Nothing

insertMissingTag :: Map Int PyExpr -> PyExpr -> Map Int PyExpr
insertMissingTag acc fallback =
  case Array.find (\t -> not (Map.member t acc)) [ 0, 1, 2 ] of
    Just t -> Map.insert t fallback acc
    Nothing -> acc

tryFuseIfChain
  :: String -> OrdTernary -> Array PyStmt -> Maybe { repl :: PyStmt, dropCount :: Int }
tryFuseIfChain vKey ord rest = do
  { cases, used } <- collectIfCases vKey rest
  bLt <- Map.lookup ord.lt cases
  bEq <- Map.lookup ord.eq_ cases
  bGt <- Map.lookup ord.gt cases
  let
    extraFail = case Array.index rest used of
      Just (PyReturn (Just (PyRuntimeCall fn []))) | fn == RN.failHelper -> 1
      _ -> 0
    dropCount = used + extraFail
    after = Array.drop dropCount rest
  if
    any (mentionsVarStmt vKey) bLt
      || any (mentionsVarStmt vKey) bEq
      || any (mentionsVarStmt vKey) bGt
      || any (mentionsVarStmt vKey) after then Nothing
  else
    Just
      { repl: PyIf (PyBinary PyLt ord.a ord.b) bLt [ PyIf (PyBinary PyEq ord.a ord.b) bEq bGt ]
      , dropCount
      }

collectIfCases :: String -> Array PyStmt -> Maybe { cases :: Map Int (Array PyStmt), used :: Int }
collectIfCases vKey rest = case Array.index rest 0 of
  Just (PyIf c t f) | not (Array.null f) ->
    collectNestedIfs vKey Map.empty (PyIf c t f) <#> \cases -> { cases, used: 1 }
  _ -> collectSeqIfs vKey 0 Map.empty rest

collectNestedIfs :: String -> Map Int (Array PyStmt) -> PyStmt -> Maybe (Map Int (Array PyStmt))
collectNestedIfs vKey acc = case _ of
  PyIf cond t f -> case matchTagEq vKey cond of
    Just tag ->
      let
        acc1 = if Map.member tag acc then acc else Map.insert tag t acc
      in
        case f of
          [ inner@(PyIf _ _ _) ] -> collectNestedIfs vKey acc1 inner
          [ PyReturn (Just (PyRuntimeCall fn [])) ] | fn == RN.failHelper -> Just acc1
          _ | Map.size acc1 == 2 -> Just (insertMissingTagBlock acc1 f)
          _ -> Nothing
    Nothing -> Nothing
  _ -> Nothing

collectSeqIfs
  :: String
  -> Int
  -> Map Int (Array PyStmt)
  -> Array PyStmt
  -> Maybe { cases :: Map Int (Array PyStmt), used :: Int }
collectSeqIfs vKey idx acc rest
  | Map.size acc == 3 = Just { cases: acc, used: idx }
  | otherwise = case Array.index rest idx of
      Just (PyIf cond t []) -> case matchTagEq vKey cond of
        Just tag ->
          let
            acc1 = if Map.member tag acc then acc else Map.insert tag t acc
          in
            collectSeqIfs vKey (idx + 1) acc1 rest
        Nothing -> Nothing
      _ -> Nothing

insertMissingTagBlock :: Map Int (Array PyStmt) -> Array PyStmt -> Map Int (Array PyStmt)
insertMissingTagBlock acc fallback =
  case Array.find (\t -> not (Map.member t acc)) [ 0, 1, 2 ] of
    Just t -> Map.insert t fallback acc
    Nothing -> acc

matchTagEq :: String -> PyExpr -> Maybe Int
matchTagEq vKey = case _ of
  PyBinary PyEq (PyVar (Qualified Nothing id_)) (PyInt k) | identToString id_ == vKey -> Just k
  PyBinary PyEq (PyInt k) (PyVar (Qualified Nothing id_)) | identToString id_ == vKey -> Just k
  _ -> Nothing

eqAtom :: PyExpr -> PyExpr -> Boolean
eqAtom a b = case a, b of
  PyVar qa, PyVar qb -> qa == qb
  PyInt x, PyInt y -> x == y
  PyStr x, PyStr y -> x == y
  PyBool x, PyBool y -> x == y
  PyFloat x, PyFloat y -> x == y && (x /= 0.0 || (1.0 / x < 0.0) == (1.0 / y < 0.0))
  PyNone, PyNone -> true
  _, _ -> false

eqSimpleExpr :: PyExpr -> PyExpr -> Boolean
eqSimpleExpr a b = case a, b of
  PyIndex x1 i1, PyIndex x2 i2 -> eqSimpleExpr x1 x2 && eqAtom i1 i2
  PyAttr x1 f1, PyAttr x2 f2 -> f1 == f2 && eqSimpleExpr x1 x2
  _, _ -> eqAtom a b

mentionsVarStmt :: String -> PyStmt -> Boolean
mentionsVarStmt key = case _ of
  PyDef d -> identToString d.name == key || any (mentionsVarStmt key) d.body
  PyAssign l r -> mentionsVarExpr key l || mentionsVarExpr key r
  PyReturn (Just e) -> mentionsVarExpr key e
  PyExprStmt e -> mentionsVarExpr key e
  PyIf c t f -> mentionsVarExpr key c || any (mentionsVarStmt key) t || any (mentionsVarStmt key) f
  PyWhile c b -> mentionsVarExpr key c || any (mentionsVarStmt key) b
  PyForRange v lo hi b ->
    identToString v == key || mentionsVarExpr key lo || mentionsVarExpr key hi
      || any (mentionsVarStmt key) b
  PyForIn v it b -> identToString v == key || mentionsVarExpr key it || any (mentionsVarStmt key) b
  PyRaise e -> mentionsVarExpr key e
  PyNonlocal ids -> any (\id_ -> identToString id_ == key) ids
  _ -> false

mentionsVarExpr :: String -> PyExpr -> Boolean
mentionsVarExpr key = go
  where
  go = case _ of
    PyVar (Qualified Nothing id_) -> identToString id_ == key
    PyList xs -> any go xs
    PyTuple xs -> any go xs
    PyDict ps -> any (\(Tuple _ e) -> go e) ps
    PyDictUpdate b ps -> go b || any (\(Tuple _ e) -> go e) ps
    PyAttr e _ -> go e
    PyIndex a i -> go a || go i
    PyCall f xs -> go f || any go xs
    PyRuntimeCall _ xs -> any go xs
    PyLambda ps b -> all (\p -> identToString p /= key) ps && go b
    PyUnary _ e -> go e
    PyBinary _ a b -> go a || go b
    PyTernary c t f -> go c || go t || go f
    PyTypeIs e _ -> go e
    _ -> false
