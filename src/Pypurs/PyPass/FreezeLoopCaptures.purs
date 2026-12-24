-- | Pure Python AST pass that freezes loop-mutated free variables captured by
-- | `PyLambda` or `PyDef` inside `while` / `for` loops (including TCO loops),
-- | preventing Python's late-binding closure capture bug.
module Pypurs.PyPass.FreezeLoopCaptures
  ( freezeModule
  ) where

import Prelude

import Data.Array as Array
import Data.Foldable (any, foldl)
import Data.Map (Map)
import Data.Map as Map
import Data.Maybe (Maybe(..))
import Data.Set (Set)
import Data.Set as Set
import Data.Tuple (Tuple(..))
import Pypurs.PyAst (PyExpr(..), PyIdent(..), PyModule, PyStmt(..), identToString)
import PureScript.Backend.Optimizer.CoreFn (Qualified(..))

-- | Freeze all closures inside loops across a `PyModule`.
freezeModule :: PyModule -> PyModule
freezeModule mod =
  mod { decls = (freezeStmts Map.empty Set.empty 0 mod.decls).stmts }

type FreezeRes a = { nextId :: Int, value :: a }

freezeStmts
  :: Map String PyIdent
  -> Set String
  -> Int
  -> Array PyStmt
  -> { nextId :: Int, bound :: Set String, stmts :: Array PyStmt }
freezeStmts loopVars bound0 next0 stmts =
  let
    step acc stmt =
      let
        r = freezeStmt loopVars acc.bound acc.nextId stmt
      in
        { nextId: r.nextId, bound: r.bound, stmts: acc.stmts <> r.stmts }
  in
    foldl step { nextId: next0, bound: bound0, stmts: [] } stmts

freezeStmt
  :: Map String PyIdent
  -> Set String
  -> Int
  -> PyStmt
  -> { nextId :: Int, bound :: Set String, stmts :: Array PyStmt }
freezeStmt loopVars boundSoFar nextId = case _ of
  PyDef d -> freezeDef loopVars boundSoFar nextId d
  PyAssign l r ->
    let
      rl = freezeExpr loopVars boundSoFar nextId l
      rr = freezeExpr loopVars boundSoFar rl.nextId r
      bound' = Set.union boundSoFar (Map.keys (collectLhs Map.empty l))
    in
      { nextId: rr.nextId, bound: bound', stmts: [ PyAssign rl.value rr.value ] }
  PyReturn Nothing -> { nextId, bound: boundSoFar, stmts: [ PyReturn Nothing ] }
  PyReturn (Just e) ->
    let
      re = freezeExpr loopVars boundSoFar nextId e
    in
      { nextId: re.nextId, bound: boundSoFar, stmts: [ PyReturn (Just re.value) ] }
  PyExprStmt e ->
    let
      re = freezeExpr loopVars boundSoFar nextId e
    in
      { nextId: re.nextId, bound: boundSoFar, stmts: [ PyExprStmt re.value ] }
  PyIf c t f ->
    let
      rc = freezeExpr loopVars boundSoFar nextId c
      rt = freezeStmts loopVars boundSoFar rc.nextId t
      rf = freezeStmts loopVars boundSoFar rt.nextId f
      bound' = Set.union boundSoFar (Set.intersection rt.bound rf.bound)
    in
      { nextId: rf.nextId, bound: bound', stmts: [ PyIf rc.value rt.stmts rf.stmts ] }
  PyWhile c b ->
    let
      rc = freezeExpr loopVars boundSoFar nextId c
      lv = Map.union (directAssigned b) loopVars
      rb = freezeStmts lv boundSoFar rc.nextId b
    in
      { nextId: rb.nextId, bound: boundSoFar, stmts: [ PyWhile rc.value rb.stmts ] }
  PyForRange v lo hi b -> freezeForRange loopVars boundSoFar nextId v lo hi b
  PyForIn v iter b -> freezeForIn loopVars boundSoFar nextId v iter b
  PyRaise e ->
    let
      re = freezeExpr loopVars boundSoFar nextId e
    in
      { nextId: re.nextId, bound: boundSoFar, stmts: [ PyRaise re.value ] }
  PyClass c ->
    { nextId, bound: Set.insert (identToString c.name) boundSoFar, stmts: [ PyClass c ] }
  other -> { nextId, bound: boundSoFar, stmts: [ other ] }

freezeForRange
  :: Map String PyIdent
  -> Set String
  -> Int
  -> PyIdent
  -> PyExpr
  -> PyExpr
  -> Array PyStmt
  -> { nextId :: Int, bound :: Set String, stmts :: Array PyStmt }
freezeForRange loopVars boundSoFar nextId v lo hi b =
  let
    rlo = freezeExpr loopVars boundSoFar nextId lo
    rhi = freezeExpr loopVars boundSoFar rlo.nextId hi
    vKey = identToString v
    lv = Map.insert vKey v (Map.union (directAssigned b) loopVars)
    rb = freezeStmts lv (Set.insert vKey boundSoFar) rhi.nextId b
  in
    { nextId: rb.nextId, bound: boundSoFar, stmts: [ PyForRange v rlo.value rhi.value rb.stmts ] }

freezeForIn
  :: Map String PyIdent
  -> Set String
  -> Int
  -> PyIdent
  -> PyExpr
  -> Array PyStmt
  -> { nextId :: Int, bound :: Set String, stmts :: Array PyStmt }
freezeForIn loopVars boundSoFar nextId v iter b =
  let
    ri = freezeExpr loopVars boundSoFar nextId iter
    vKey = identToString v
    lv = Map.insert vKey v (Map.union (directAssigned b) loopVars)
    rb = freezeStmts lv (Set.insert vKey boundSoFar) ri.nextId b
  in
    { nextId: rb.nextId, bound: boundSoFar, stmts: [ PyForIn v ri.value rb.stmts ] }

freezeDef
  :: Map String PyIdent
  -> Set String
  -> Int
  -> { name :: PyIdent, params :: Array PyIdent, body :: Array PyStmt }
  -> { nextId :: Int, bound :: Set String, stmts :: Array PyStmt }
freezeDef loopVars boundSoFar nextId d =
  let
    nameKey = identToString d.name
    ownKeys = Set.union (Set.insert nameKey (Set.fromFoldable (map identToString d.params)))
      (Map.keys (directAssigned d.body))
    outerLv = Map.filterKeys (\k -> not (Set.member k ownKeys)) loopVars
    innerBound = Set.union boundSoFar
      (Set.insert nameKey (Set.fromFoldable (map identToString d.params)))
    rb = freezeStmts outerLv innerBound nextId d.body
    d' = d { body = rb.stmts }
    used = collectUsedStmts
      (Set.insert nameKey (Set.fromFoldable (map identToString d.params)))
      d'.body
    capturable = Map.filterKeys (\k -> Set.member k boundSoFar) outerLv
    captured = Array.mapMaybe (\k -> Map.lookup k capturable) (Array.fromFoldable used)
    bound' = Set.insert nameKey boundSoFar
  in
    if Array.null captured || hasNonlocal d'.body then
      { nextId: rb.nextId, bound: bound', stmts: [ PyDef d' ] }
    else
      let
        capFn = PyGenIdent ("_cap_" <> show rb.nextId)
        wrapper = PyDef
          { name: capFn
          , params: captured
          , body: [ PyDef d', PyReturn (Just (localVar d.name)) ]
          }
        callAssign = PyAssign (localVar d.name) (PyCall (localVar capFn) (map localVar captured))
      in
        { nextId: rb.nextId + 1, bound: bound', stmts: [ wrapper, callAssign ] }

freezeExpr :: Map String PyIdent -> Set String -> Int -> PyExpr -> FreezeRes PyExpr
freezeExpr loopVars boundSoFar nextId = case _ of
  PyLambda params body -> freezeLambda loopVars boundSoFar nextId params body
  PyList xs -> mapExprs loopVars boundSoFar nextId PyList xs
  PyTuple xs -> mapExprs loopVars boundSoFar nextId PyTuple xs
  PyDict pairs -> mapPairs loopVars boundSoFar nextId PyDict pairs
  PyDictUpdate base pairs ->
    let
      rb = freezeExpr loopVars boundSoFar nextId base
    in
      mapPairs loopVars boundSoFar rb.nextId (PyDictUpdate rb.value) pairs
  PyAttr e f ->
    let
      re = freezeExpr loopVars boundSoFar nextId e
    in
      { nextId: re.nextId, value: PyAttr re.value f }
  PyIndex e i ->
    let
      re = freezeExpr loopVars boundSoFar nextId e
      ri = freezeExpr loopVars boundSoFar re.nextId i
    in
      { nextId: ri.nextId, value: PyIndex re.value ri.value }
  PyCall f args ->
    let
      rf = freezeExpr loopVars boundSoFar nextId f
    in
      mapExprs loopVars boundSoFar rf.nextId (PyCall rf.value) args
  PyRuntimeCall h args -> mapExprs loopVars boundSoFar nextId (PyRuntimeCall h) args
  PyUnary op e ->
    let
      re = freezeExpr loopVars boundSoFar nextId e
    in
      { nextId: re.nextId, value: PyUnary op re.value }
  PyBinary op a b ->
    let
      ra = freezeExpr loopVars boundSoFar nextId a
      rb = freezeExpr loopVars boundSoFar ra.nextId b
    in
      { nextId: rb.nextId, value: PyBinary op ra.value rb.value }
  PyTernary c t f ->
    let
      rc = freezeExpr loopVars boundSoFar nextId c
      rt = freezeExpr loopVars boundSoFar rc.nextId t
      rf = freezeExpr loopVars boundSoFar rt.nextId f
    in
      { nextId: rf.nextId, value: PyTernary rc.value rt.value rf.value }
  PyTypeIs e q ->
    let
      re = freezeExpr loopVars boundSoFar nextId e
    in
      { nextId: re.nextId, value: PyTypeIs re.value q }
  other -> { nextId, value: other }

freezeLambda
  :: Map String PyIdent -> Set String -> Int -> Array PyIdent -> PyExpr -> FreezeRes PyExpr
freezeLambda loopVars boundSoFar nextId params body =
  let
    pKeys = Set.fromFoldable (map identToString params)
    outerLv = Map.filterKeys (\k -> not (Set.member k pKeys)) loopVars
    innerBound = Set.union boundSoFar pKeys
    rb = freezeExpr outerLv innerBound nextId body
    used = collectUsedExpr pKeys Set.empty rb.value
    capturable = Map.filterKeys (\k -> Set.member k boundSoFar) outerLv
    captured = Array.mapMaybe (\k -> Map.lookup k capturable) (Array.fromFoldable used)
    lam = PyLambda params rb.value
  in
    if Array.null captured then
      { nextId: rb.nextId, value: lam }
    else
      { nextId: rb.nextId
      , value: PyCall (PyLambda captured lam) (map localVar captured)
      }

mapExprs
  :: Map String PyIdent
  -> Set String
  -> Int
  -> (Array PyExpr -> PyExpr)
  -> Array PyExpr
  -> FreezeRes PyExpr
mapExprs loopVars boundSoFar next0 wrap xs =
  let
    step acc e =
      let
        r = freezeExpr loopVars boundSoFar acc.nextId e
      in
        { nextId: r.nextId, out: Array.snoc acc.out r.value }
    res = foldl step { nextId: next0, out: [] } xs
  in
    { nextId: res.nextId, value: wrap res.out }

mapPairs
  :: Map String PyIdent
  -> Set String
  -> Int
  -> (Array (Tuple String PyExpr) -> PyExpr)
  -> Array (Tuple String PyExpr)
  -> FreezeRes PyExpr
mapPairs loopVars boundSoFar next0 wrap pairs =
  let
    step acc (Tuple k e) =
      let
        r = freezeExpr loopVars boundSoFar acc.nextId e
      in
        { nextId: r.nextId, out: Array.snoc acc.out (Tuple k r.value) }
    res = foldl step { nextId: next0, out: [] } pairs
  in
    { nextId: res.nextId, value: wrap res.out }

directAssigned :: Array PyStmt -> Map String PyIdent
directAssigned = foldl step Map.empty
  where
  step m = case _ of
    PyAssign lhs _ -> collectLhs m lhs
    PyDef d -> Map.insert (identToString d.name) d.name m
    PyIf _ t f -> Map.union (directAssigned f) (Map.union (directAssigned t) m)
    PyWhile _ b -> Map.union (directAssigned b) m
    PyForRange v _ _ b -> Map.union (directAssigned b) (Map.insert (identToString v) v m)
    PyForIn v _ b -> Map.union (directAssigned b) (Map.insert (identToString v) v m)
    _ -> m

collectLhs :: Map String PyIdent -> PyExpr -> Map String PyIdent
collectLhs m = case _ of
  PyVar (Qualified Nothing id_) -> Map.insert (identToString id_) id_ m
  PyTuple xs -> foldl collectLhs m xs
  _ -> m

hasNonlocal :: Array PyStmt -> Boolean
hasNonlocal = any check
  where
  check = case _ of
    PyNonlocal _ -> true
    PyDef d -> hasNonlocal d.body
    PyIf _ t f -> hasNonlocal t || hasNonlocal f
    PyWhile _ b -> hasNonlocal b
    PyForRange _ _ _ b -> hasNonlocal b
    PyForIn _ _ b -> hasNonlocal b
    _ -> false

collectUsedStmts :: Set String -> Array PyStmt -> Set String
collectUsedStmts bound0 stmts =
  (foldl step { bound: bound0, used: Set.empty } stmts).used
  where
  step acc stmt =
    let
      u' = collectUsedStmt acc.bound acc.used stmt
      b' = addBound acc.bound stmt
    in
      { bound: b', used: u' }

addBound :: Set String -> PyStmt -> Set String
addBound b = case _ of
  PyDef d -> Set.insert (identToString d.name) b
  PyClass c -> Set.insert (identToString c.name) b
  PyAssign lhs _ -> Set.union b (Map.keys (collectLhs Map.empty lhs))
  _ -> b

collectUsedStmt :: Set String -> Set String -> PyStmt -> Set String
collectUsedStmt bound acc = case _ of
  PyDef d ->
    let
      b' = Set.union bound
        (Set.insert (identToString d.name) (Set.fromFoldable (map identToString d.params)))
    in
      Set.union acc (collectUsedStmts b' d.body)
  PyAssign lhs r ->
    let
      a1 = collectUsedExpr bound acc r
    in
      case lhs of
        PyVar (Qualified Nothing _) -> a1
        PyTuple _ -> a1
        _ -> collectUsedExpr bound a1 lhs
  PyReturn (Just e) -> collectUsedExpr bound acc e
  PyExprStmt e -> collectUsedExpr bound acc e
  PyIf c t f ->
    let
      a1 = collectUsedExpr bound acc c
      a2 = Set.union a1 (collectUsedStmts bound t)
    in
      Set.union a2 (collectUsedStmts bound f)
  PyWhile c b -> Set.union (collectUsedExpr bound acc c) (collectUsedStmts bound b)
  PyForRange v lo hi b ->
    Set.union (collectUsedExpr bound (collectUsedExpr bound acc lo) hi)
      (collectUsedStmts (Set.insert (identToString v) bound) b)
  PyForIn v iter b ->
    Set.union (collectUsedExpr bound acc iter)
      (collectUsedStmts (Set.insert (identToString v) bound) b)
  PyRaise e -> collectUsedExpr bound acc e
  _ -> acc

collectUsedExpr :: Set String -> Set String -> PyExpr -> Set String
collectUsedExpr bound acc = case _ of
  PyVar (Qualified Nothing id_) ->
    let
      k = identToString id_
    in
      if Set.member k bound then acc else Set.insert k acc
  PyList xs -> foldl (collectUsedExpr bound) acc xs
  PyTuple xs -> foldl (collectUsedExpr bound) acc xs
  PyDict pairs -> foldl (\a (Tuple _ e) -> collectUsedExpr bound a e) acc pairs
  PyDictUpdate base pairs ->
    foldl (\a (Tuple _ e) -> collectUsedExpr bound a e) (collectUsedExpr bound acc base) pairs
  PyAttr e _ -> collectUsedExpr bound acc e
  PyIndex e i -> collectUsedExpr bound (collectUsedExpr bound acc e) i
  PyCall f args -> foldl (collectUsedExpr bound) (collectUsedExpr bound acc f) args
  PyRuntimeCall _ args -> foldl (collectUsedExpr bound) acc args
  PyLambda params body ->
    collectUsedExpr (Set.union bound (Set.fromFoldable (map identToString params))) acc body
  PyUnary _ e -> collectUsedExpr bound acc e
  PyBinary _ a b -> collectUsedExpr bound (collectUsedExpr bound acc a) b
  PyTernary c t f ->
    collectUsedExpr bound (collectUsedExpr bound (collectUsedExpr bound acc c) t) f
  PyTypeIs e _ -> collectUsedExpr bound acc e
  _ -> acc

localVar :: PyIdent -> PyExpr
localVar id_ = PyVar (Qualified Nothing id_)
