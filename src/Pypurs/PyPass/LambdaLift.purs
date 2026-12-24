-- | Pure Python AST pass that lambda-lifts deeply nested `def` declarations
-- | to module top-level so emitted Python stays well below CPython's hard
-- | MAXINDENT = 100 parser limit for arbitrarily deep monadic `do` chains.
module Pypurs.PyPass.LambdaLift
  ( liftModule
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
import Pypurs.Budget as Budget
import Pypurs.PyAst (PyExpr(..), PyIdent(..), PyModule, PyStmt(..), identToString)
import PureScript.Backend.Optimizer.CoreFn (Qualified(..))

type LiftState =
  { nextId :: Int
  , lifted :: Array PyStmt
  }

-- | Lift deeply nested non-recursive `PyDef`s in a `PyModule` to module top level.
liftModule :: PyModule -> PyModule
liftModule mod =
  let
    step acc stmt =
      let
        res = liftStmt 0 Map.empty Map.empty { nextId: acc.nextId, lifted: [] } stmt
      in
        { nextId: res.st.nextId
        , decls: acc.decls <> res.st.lifted <> [ res.stmt ]
        }
    final = foldl step { nextId: 0, decls: [] } mod.decls
  in
    mod { decls = final.decls }

liftStmts
  :: Int
  -> Map String PyIdent
  -> Map String PyIdent
  -> LiftState
  -> Array PyStmt
  -> { st :: LiftState, stmts :: Array PyStmt }
liftStmts depth enclosing bound0 st0 stmts =
  let
    step acc stmt =
      let
        r = liftStmt depth enclosing acc.bound acc.st stmt
        bound' = recordBoundStmt acc.bound stmt
      in
        { st: r.st, bound: bound', stmts: Array.snoc acc.stmts r.stmt }
    final = foldl step { st: st0, bound: bound0, stmts: [] } stmts
  in
    { st: final.st, stmts: final.stmts }

liftStmt
  :: Int
  -> Map String PyIdent
  -> Map String PyIdent
  -> LiftState
  -> PyStmt
  -> { st :: LiftState, stmt :: PyStmt }
liftStmt depth enclosing boundSoFar st stmt = case stmt of
  PyDef d -> liftDef depth enclosing boundSoFar st d
  PyIf c t f ->
    let
      rt = liftStmts (depth + 1) enclosing boundSoFar st t
      rf = liftStmts (depth + 1) enclosing boundSoFar rt.st f
    in
      { st: rf.st, stmt: PyIf c rt.stmts rf.stmts }
  PyWhile c b ->
    let
      rb = liftStmts (depth + 1) enclosing boundSoFar st b
    in
      { st: rb.st, stmt: PyWhile c rb.stmts }
  PyForRange v lo hi b ->
    let
      vKey = identToString v
      enc' = Map.insert vKey v enclosing
      bnd' = Map.insert vKey v boundSoFar
      rb = liftStmts (depth + 1) enc' bnd' st b
    in
      { st: rb.st, stmt: PyForRange v lo hi rb.stmts }
  PyForIn v iter b ->
    let
      vKey = identToString v
      enc' = Map.insert vKey v enclosing
      bnd' = Map.insert vKey v boundSoFar
      rb = liftStmts (depth + 1) enc' bnd' st b
    in
      { st: rb.st, stmt: PyForIn v iter rb.stmts }
  other -> { st, stmt: other }

liftDef
  :: Int
  -> Map String PyIdent
  -> Map String PyIdent
  -> LiftState
  -> { name :: PyIdent, params :: Array PyIdent, body :: Array PyStmt }
  -> { st :: LiftState, stmt :: PyStmt }
liftDef depth enclosing boundSoFar st d =
  let
    paramSet = Set.fromFoldable (map identToString d.params)
    freeKeys = collectUsedStmts paramSet d.body
    nameStr = identToString d.name
    canLift =
      depth >= Budget.maxNestingDepth
        && not (hasNonlocal d.body)
        && not (Set.member nameStr freeKeys)
        && allInBound freeKeys enclosing boundSoFar
  in
    if canLift then
      performLift enclosing st d freeKeys
    else
      let
        innerEnc = Map.union (identMap d.params) (Map.union (directLocalMap d.body) enclosing)
        innerBound = Map.union (identMap d.params) boundSoFar
        rb = liftStmts (depth + 1) innerEnc innerBound st d.body
      in
        { st: rb.st, stmt: PyDef (d { body = rb.stmts }) }

performLift
  :: Map String PyIdent
  -> LiftState
  -> { name :: PyIdent, params :: Array PyIdent, body :: Array PyStmt }
  -> Set String
  -> { st :: LiftState, stmt :: PyStmt }
performLift enclosing st d freeKeys =
  let
    freeIdents = Array.mapMaybe (\k -> Map.lookup k enclosing) (Array.fromFoldable freeKeys)
    liftName = PyGenIdent ("_lift_" <> show st.nextId)
    st1 = st { nextId = st.nextId + 1 }
    liftParams = freeIdents <> d.params
    paramMap = identMap liftParams
    innerEnc = Map.union paramMap (directLocalMap d.body)
    rb = liftStmts 1 innerEnc paramMap st1 d.body
    liftedDef = PyDef { name: liftName, params: liftParams, body: rb.stmts }
    st2 = rb.st { lifted = Array.snoc rb.st.lifted liftedDef }
    replacement = mkReplacement d.name liftName freeIdents d.params
  in
    { st: st2, stmt: replacement }

mkReplacement :: PyIdent -> PyIdent -> Array PyIdent -> Array PyIdent -> PyStmt
mkReplacement origName liftName freeIdents origParams =
  if Array.null freeIdents then
    PyAssign (localVar origName) (localVar liftName)
  else
    let
      capParams = Array.mapWithIndex (\i _ -> PyGenIdent ("_cap_" <> show i)) freeIdents
      fwdParams = Array.mapWithIndex (\i _ -> PyGenIdent ("_arg_" <> show i)) origParams
      callExpr = PyCall (localVar liftName) (map localVar capParams <> map localVar fwdParams)
      innerLam = PyLambda fwdParams callExpr
      outerCall = PyCall (PyLambda capParams innerLam) (map localVar freeIdents)
    in
      PyAssign (localVar origName) outerCall

allInBound :: Set String -> Map String PyIdent -> Map String PyIdent -> Boolean
allInBound freeKeys enclosing boundSoFar =
  Array.all
    (\k -> not (Map.member k enclosing) || Map.member k boundSoFar)
    (Array.fromFoldable freeKeys)

identMap :: Array PyIdent -> Map String PyIdent
identMap = foldl (\m id_ -> Map.insert (identToString id_) id_ m) Map.empty

directLocals :: Array PyIdent -> Array PyStmt -> Set String
directLocals params stmts =
  Set.union (Set.fromFoldable (map identToString params)) (Map.keys (directLocalMap stmts))

directLocalMap :: Array PyStmt -> Map String PyIdent
directLocalMap = foldl step Map.empty
  where
  step m = case _ of
    PyDef d -> Map.insert (identToString d.name) d.name m
    PyClass c -> Map.insert (identToString c.name) c.name m
    PyAssign (PyVar (Qualified Nothing id_)) _ -> Map.insert (identToString id_) id_ m
    PyIf _ t f -> Map.union (directLocalMap f) (Map.union (directLocalMap t) m)
    PyWhile _ b -> Map.union (directLocalMap b) m
    PyForRange v _ _ b -> Map.union (directLocalMap b) (Map.insert (identToString v) v m)
    PyForIn v _ b -> Map.union (directLocalMap b) (Map.insert (identToString v) v m)
    _ -> m

recordBoundStmt :: Map String PyIdent -> PyStmt -> Map String PyIdent
recordBoundStmt m = case _ of
  PyDef d -> Map.insert (identToString d.name) d.name m
  PyClass c -> Map.insert (identToString c.name) c.name m
  PyAssign (PyVar (Qualified Nothing id_)) _ -> Map.insert (identToString id_) id_ m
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
      b' = addStmtBound acc.bound stmt
    in
      { bound: b', used: u' }

addStmtBound :: Set String -> PyStmt -> Set String
addStmtBound bound = case _ of
  PyDef d -> Set.insert (identToString d.name) bound
  PyClass c -> Set.insert (identToString c.name) bound
  PyAssign (PyVar (Qualified Nothing id_)) _ -> Set.insert (identToString id_) bound
  _ -> bound

collectUsedStmt :: Set String -> Set String -> PyStmt -> Set String
collectUsedStmt bound acc = case _ of
  PyDef d ->
    let
      b' = Set.union bound (directLocals d.params d.body)
    in
      Set.union acc (collectUsedStmts b' d.body)
  PyClass _ -> acc
  PyAssign (PyVar (Qualified Nothing _)) r -> collectUsedExpr bound acc r
  PyAssign l r -> collectUsedExpr bound (collectUsedExpr bound acc l) r
  PyReturn Nothing -> acc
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
    let
      a1 = collectUsedExpr bound (collectUsedExpr bound acc lo) hi
    in
      Set.union a1 (collectUsedStmts (Set.insert (identToString v) bound) b)
  PyForIn v iter b ->
    let
      a1 = collectUsedExpr bound acc iter
    in
      Set.union a1 (collectUsedStmts (Set.insert (identToString v) bound) b)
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
    let
      b' = Set.union bound (Set.fromFoldable (map identToString params))
    in
      collectUsedExpr b' acc body
  PyUnary _ e -> collectUsedExpr bound acc e
  PyBinary _ a b -> collectUsedExpr bound (collectUsedExpr bound acc a) b
  PyTernary c t f ->
    collectUsedExpr bound (collectUsedExpr bound (collectUsedExpr bound acc c) t) f
  PyTypeIs e _ -> collectUsedExpr bound acc e
  _ -> acc

localVar :: PyIdent -> PyExpr
localVar id_ = PyVar (Qualified Nothing id_)
