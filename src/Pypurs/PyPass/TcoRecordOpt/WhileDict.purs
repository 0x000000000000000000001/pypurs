-- | General flat-record state scalarization for `while True:` loops (including
-- | lowered `Effect`/`ST` `tailRecM` loops). Replaces per-iteration dict state
-- | allocations `{ "i": ..., "j": ... }` with local scalar variables.
module Pypurs.PyPass.TcoRecordOpt.WhileDict
  ( optimizeWhileDicts
  ) where

import Prelude

import Data.Array as Array
import Data.Foldable (all, any, foldl)
import Data.Map (Map)
import Data.Map as Map
import Data.Maybe (Maybe(..))
import Data.Set (Set)
import Data.Set as Set
import Data.Tuple (Tuple(..))
import Pypurs.PyAst (PyExpr(..), PyIdent(..), PyStmt(..), identToString)
import PureScript.Backend.Optimizer.CoreFn (Qualified(..))

optimizeWhileDicts :: Array PyStmt -> Array PyStmt
optimizeWhileDicts stmts0 = scan 0 (map descend stmts0)

descend :: PyStmt -> PyStmt
descend = case _ of
  PyDef d -> PyDef (d { body = optimizeWhileDicts d.body })
  PyIf c t f -> PyIf c (optimizeWhileDicts t) (optimizeWhileDicts f)
  PyWhile c b -> PyWhile c (optimizeWhileDicts b)
  PyForRange v lo hi b -> PyForRange v lo hi (optimizeWhileDicts b)
  PyForIn v it b -> PyForIn v it (optimizeWhileDicts b)
  other -> other

scan :: Int -> Array PyStmt -> Array PyStmt
scan i stmts
  | i + 1 >= Array.length stmts = stmts
  | otherwise = case tryScalarizeAt i stmts of
      Just next -> scan (i + 1) next
      Nothing -> scan (i + 1) stmts

tryScalarizeAt :: Int -> Array PyStmt -> Maybe (Array PyStmt)
tryScalarizeAt i stmts = case Array.index stmts i, Array.index stmts (i + 1) of
  Just (PyAssign (PyVar (Qualified Nothing stateId)) (PyDict initPairs)),
  Just (PyWhile (PyBool true) body)
    | not (Array.null initPairs) ->
        let
          stateKey = identToString stateId
          keys = map (\(Tuple k _) -> k) initPairs
          keySet = Set.fromFoldable keys
          afterLoop = Array.drop (i + 2) stmts
        in
          if
            Set.size keySet /= Array.length keys
              || any (\(Tuple _ v) -> mentionsVarExpr stateKey v) initPairs
              || any (mentionsVarStmt stateKey) afterLoop
              || not (checkStmtsSafe stateKey keySet body) then Nothing
          else
            let
              used0 = collectBlockNames stmts
              scalarMap = allocScalars used0 stateKey keys
              initStmts = Array.mapMaybe
                (\(Tuple k v) -> map (\sv -> PyAssign (localVar sv) v) (Map.lookup k scalarMap))
                initPairs
              body' = rewriteStmts stateKey scalarMap body
            in
              Just (Array.take i stmts <> initStmts <> [ PyWhile (PyBool true) body' ] <> afterLoop)
  _, _ -> Nothing

allocScalars :: Set String -> String -> Array String -> Map String PyIdent
allocScalars used0 stateKey keys =
  (foldl step { acc: Map.empty, used: used0, idx: 0 } keys).acc
  where
  step st k =
    let
      name = freshName st.used ("_el_" <> stateKey <> "_" <> show st.idx)
    in
      { acc: Map.insert k (PyGenIdent name) st.acc
      , used: Set.insert name st.used
      , idx: st.idx + 1
      }

freshName :: Set String -> String -> String
freshName used base =
  if not (Set.member base used) then base
  else go 1
  where
  go n =
    let
      cand = base <> "_" <> show n
    in
      if not (Set.member cand used) then cand else go (n + 1)

checkStmtsSafe :: String -> Set String -> Array PyStmt -> Boolean
checkStmtsSafe key keySet = all (checkStmtSafe key keySet)

checkStmtSafe :: String -> Set String -> PyStmt -> Boolean
checkStmtSafe key keySet = case _ of
  PyDef d -> not (any (mentionsVarStmt key) d.body)
  PyAssign (PyVar (Qualified Nothing v)) (PyDict pairs) | identToString v == key ->
    let
      pKeys = Set.fromFoldable (map (\(Tuple k _) -> k) pairs)
    in
      pKeys == keySet && Array.length pairs == Set.size keySet
        && all (\(Tuple _ e) -> checkExprSafe key keySet e) pairs
  PyAssign (PyVar (Qualified Nothing v)) (PyDictUpdate (PyVar (Qualified Nothing base)) pairs)
    | identToString v == key && identToString base == key ->
        not (Array.null pairs)
          && all (\(Tuple k e) -> Set.member k keySet && checkExprSafe key keySet e) pairs
  PyAssign lhs rhs ->
    not (mentionsVarExpr key lhs) && checkExprSafe key keySet rhs
  PyReturn (Just e) -> checkExprSafe key keySet e
  PyReturn Nothing -> true
  PyExprStmt e -> checkExprSafe key keySet e
  PyIf c t f ->
    checkExprSafe key keySet c && checkStmtsSafe key keySet t && checkStmtsSafe key keySet f
  PyWhile c b -> checkExprSafe key keySet c && checkStmtsSafe key keySet b
  PyForRange v lo hi b ->
    identToString v /= key && checkExprSafe key keySet lo && checkExprSafe key keySet hi
      && checkStmtsSafe key keySet b
  PyForIn v it b ->
    identToString v /= key && checkExprSafe key keySet it && checkStmtsSafe key keySet b
  PyRaise e -> checkExprSafe key keySet e
  PyNonlocal ids -> not (any (\id_ -> identToString id_ == key) ids)
  _ -> true

checkExprSafe :: String -> Set String -> PyExpr -> Boolean
checkExprSafe key keySet = go
  where
  go = case _ of
    PyIndex (PyVar (Qualified Nothing v)) (PyStr k) | identToString v == key -> Set.member k keySet
    PyVar (Qualified Nothing v) -> identToString v /= key
    PyLambda _ b -> not (mentionsVarExpr key b)
    PyList xs -> all go xs
    PyTuple xs -> all go xs
    PyDict ps -> all (\(Tuple _ e) -> go e) ps
    PyDictUpdate b ps -> go b && all (\(Tuple _ e) -> go e) ps
    PyAttr e _ -> go e
    PyIndex a i -> go a && go i
    PyCall f xs -> go f && all go xs
    PyRuntimeCall _ xs -> all go xs
    PyUnary _ e -> go e
    PyBinary _ a b -> go a && go b
    PyTernary c t f -> go c && go t && go f
    PyTypeIs e _ -> go e
    _ -> true

rewriteStmts :: String -> Map String PyIdent -> Array PyStmt -> Array PyStmt
rewriteStmts key sm = map (rewriteStmt key sm)

rewriteStmt :: String -> Map String PyIdent -> PyStmt -> PyStmt
rewriteStmt key sm = case _ of
  PyAssign (PyVar (Qualified Nothing v)) (PyDict pairs) | identToString v == key ->
    emitAtomicUpdate key sm pairs
  PyAssign (PyVar (Qualified Nothing v)) (PyDictUpdate (PyVar (Qualified Nothing base)) pairs)
    | identToString v == key && identToString base == key ->
        emitAtomicUpdate key sm pairs
  PyAssign lhs rhs -> PyAssign (rewriteExpr key sm lhs) (rewriteExpr key sm rhs)
  PyReturn (Just e) -> PyReturn (Just (rewriteExpr key sm e))
  PyExprStmt e -> PyExprStmt (rewriteExpr key sm e)
  PyIf c t f -> PyIf (rewriteExpr key sm c) (rewriteStmts key sm t) (rewriteStmts key sm f)
  PyWhile c b -> PyWhile (rewriteExpr key sm c) (rewriteStmts key sm b)
  PyForRange v lo hi b ->
    PyForRange v (rewriteExpr key sm lo) (rewriteExpr key sm hi) (rewriteStmts key sm b)
  PyForIn v it b -> PyForIn v (rewriteExpr key sm it) (rewriteStmts key sm b)
  PyRaise e -> PyRaise (rewriteExpr key sm e)
  other -> other

emitAtomicUpdate :: String -> Map String PyIdent -> Array (Tuple String PyExpr) -> PyStmt
emitAtomicUpdate key sm pairs =
  let
    resolved = Array.mapMaybe
      (\(Tuple k e) -> map (\sv -> Tuple sv (rewriteExpr key sm e)) (Map.lookup k sm))
      pairs
  in
    case resolved of
      [ Tuple sv e ] -> PyAssign (localVar sv) e
      _ ->
        PyAssign
          (PyTuple (map (\(Tuple sv _) -> localVar sv) resolved))
          (PyTuple (map (\(Tuple _ e) -> e) resolved))

rewriteExpr :: String -> Map String PyIdent -> PyExpr -> PyExpr
rewriteExpr key sm = go
  where
  go = case _ of
    PyIndex (PyVar (Qualified Nothing v)) (PyStr k) | identToString v == key ->
      case Map.lookup k sm of
        Just sv -> localVar sv
        Nothing -> PyIndex (PyVar (Qualified Nothing v)) (PyStr k)
    PyList xs -> PyList (map go xs)
    PyTuple xs -> PyTuple (map go xs)
    PyDict ps -> PyDict (map (\(Tuple k e) -> Tuple k (go e)) ps)
    PyDictUpdate b ps -> PyDictUpdate (go b) (map (\(Tuple k e) -> Tuple k (go e)) ps)
    PyAttr e f -> PyAttr (go e) f
    PyIndex a i -> PyIndex (go a) (go i)
    PyCall f xs -> PyCall (go f) (map go xs)
    PyRuntimeCall h xs -> PyRuntimeCall h (map go xs)
    PyUnary op e -> PyUnary op (go e)
    PyBinary op a b -> PyBinary op (go a) (go b)
    PyTernary c t f -> PyTernary (go c) (go t) (go f)
    PyTypeIs e q -> PyTypeIs (go e) q
    other -> other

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
mentionsVarExpr key e = Set.member key (collectExprNames Set.empty e)

collectBlockNames :: Array PyStmt -> Set String
collectBlockNames = foldl collectStmtNames Set.empty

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

localVar :: PyIdent -> PyExpr
localVar = PyVar <<< Qualified Nothing
