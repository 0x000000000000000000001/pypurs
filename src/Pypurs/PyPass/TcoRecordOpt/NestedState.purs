-- | General nested `Tuple` / `Record` accumulator scalarization for TCO
-- | `while True:` functions. Unpacks uniquely structured product/record
-- | accumulators on function entry, updates flat local scalars inside the loop
-- | (zero per-iteration tuple/dict allocations), and reconstructs the result
-- | once at `return`.
module Pypurs.PyPass.TcoRecordOpt.NestedState
  ( optimizeNestedState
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
import Pypurs.PyPass.Peephole.Compare (mentionsVarExpr, mentionsVarStmt)
import Pypurs.PyPass.TcoRecordOpt.NestedState.Alias (pushBranchAliases)
import PureScript.Backend.Optimizer.CoreFn (Qualified(..))

data Step = StepIdx Int | StepKey String

derive instance Eq Step
derive instance Ord Step

data StateShape
  = SLeaf
  | STuple (Array StateShape)
  | SDict (Array (Tuple String StateShape))

derive instance Eq StateShape

optimizeNestedState :: Array PyStmt -> Array PyStmt
optimizeNestedState = map optStmt

optStmt :: PyStmt -> PyStmt
optStmt = case _ of
  PyDef d -> optDef d
  PyIf c t f -> PyIf c (map optStmt t) (map optStmt f)
  PyWhile c b -> PyWhile c (map optStmt b)
  PyForRange v lo hi b -> PyForRange v lo hi (map optStmt b)
  PyForIn v it b -> PyForIn v it (map optStmt b)
  other -> other

optDef :: { name :: PyIdent, params :: Array PyIdent, body :: Array PyStmt } -> PyStmt
optDef d =
  let
    body0 = map optStmt d.body
  in
    case body0 of
      [ PyWhile (PyBool true) loopBody ] ->
        let
          pushed = pushBranchAliases d.params loopBody
        in
          case tryScalarizeParams d.params pushed of
            Just { preStmts, loopStmts } ->
              PyDef (d { body = preStmts <> [ PyWhile (PyBool true) loopStmts ] })
            Nothing -> PyDef (d { body = body0 })
      _ -> PyDef (d { body = body0 })

tryScalarizeParams
  :: Array PyIdent
  -> Array PyStmt
  -> Maybe { preStmts :: Array PyStmt, loopStmts :: Array PyStmt }
tryScalarizeParams params body = foldl step Nothing params
  where
  step acc pId =
    let
      curPre = case acc of
        Just r -> r.preStmts
        Nothing -> []
      curLoop = case acc of
        Just r -> r.loopStmts
        Nothing -> body
      used = collectNamesStmts
        (collectNamesStmts (Set.fromFoldable (map identToString params)) curPre)
        curLoop
    in
      case tryScalarizeOne used pId curLoop of
        Just r -> Just { preStmts: curPre <> r.preStmts, loopStmts: r.loopStmts }
        Nothing -> acc

tryScalarizeOne
  :: Set String
  -> PyIdent
  -> Array PyStmt
  -> Maybe { preStmts :: Array PyStmt, loopStmts :: Array PyStmt }
tryScalarizeOne used pId body = do
  let pKey = identToString pId
  shape <- inferConsistentShape pKey body
  let paths = shapePaths shape
  if Array.length paths < 2 || Array.length paths > 16 then Nothing
  else if not (checkAllUsesSafe pKey shape body) then Nothing
  else
    let
      pathMap = allocPathVars used pKey paths
      preStmts = Array.mapMaybe
        ( \p -> map (\sv -> PyAssign (localVar sv) (buildPathExpr (localVar pId) p))
            (Map.lookup p pathMap)
        )
        paths
      loopStmts = Array.concatMap (rewriteStmt pKey shape pathMap) body
    in
      Just { preStmts, loopStmts }

inferConsistentShape :: String -> Array PyStmt -> Maybe StateShape
inferConsistentShape pKey stmts = do
  shapes <- gatherShapes stmts
  case Array.uncons shapes of
    Nothing -> Nothing
    Just { head, tail } ->
      if head == SLeaf then Nothing
      else if all (_ == head) tail then Just head
      else Nothing
  where
  gatherShapes = foldl
    ( \mb s -> do
        acc <- mb
        more <- gatherStmt s
        pure (acc <> more)
    )
    (Just [])
  gatherStmt = case _ of
    PyDef d -> if mentionsVarStmt pKey (PyDef d) then Nothing else Just []
    PyAssign (PyVar (Qualified Nothing v)) rhs | identToString v == pKey -> case rhs of
      PyVar (Qualified Nothing r) | identToString r == pKey -> Just []
      _ -> case inferExprShape rhs of
        Just sh | sh /= SLeaf -> Just [ sh ]
        _ -> Nothing
    PyAssign lhs _ | mentionsVarExpr pKey lhs -> Nothing
    PyIf _ t f -> do
      ts <- gatherShapes t
      fs <- gatherShapes f
      pure (ts <> fs)
    PyWhile _ b -> gatherShapes b
    PyForRange v _ _ b -> if identToString v == pKey then Nothing else gatherShapes b
    PyForIn v _ b -> if identToString v == pKey then Nothing else gatherShapes b
    _ -> Just []

inferExprShape :: PyExpr -> Maybe StateShape
inferExprShape = case _ of
  PyTuple xs | Array.length xs >= 2 && not (isLikelySumTag xs) ->
    map STuple (traverseMaybe inferExprShape xs)
  PyDict ps | not (Array.null ps) ->
    let
      keys = map (\(Tuple k _) -> k) ps
    in
      if Set.size (Set.fromFoldable keys) /= Array.length keys then Nothing
      else map SDict (traverseMaybe (\(Tuple k v) -> map (Tuple k) (inferExprShape v)) ps)
  PyTernary _ t f -> do
    st <- inferExprShape t
    sf <- inferExprShape f
    if st == sf then Just st else Nothing
  _ -> Just SLeaf

isLikelySumTag :: Array PyExpr -> Boolean
isLikelySumTag xs = case Array.head xs of
  Just (PyInt _) -> true
  _ -> false

shapePaths :: StateShape -> Array (Array Step)
shapePaths = go []
  where
  go prefix = case _ of
    SLeaf -> [ prefix ]
    STuple xs ->
      Array.concat (Array.mapWithIndex (\i s -> go (Array.snoc prefix (StepIdx i)) s) xs)
    SDict ps -> Array.concat (map (\(Tuple k s) -> go (Array.snoc prefix (StepKey k)) s) ps)

buildPathExpr :: PyExpr -> Array Step -> PyExpr
buildPathExpr = foldl \e step -> case step of
  StepIdx i -> PyIndex e (PyInt i)
  StepKey k -> PyIndex e (PyStr k)

reconstructTree :: StateShape -> Map (Array Step) PyIdent -> PyExpr
reconstructTree sh m = go [] sh
  where
  go prefix = case _ of
    SLeaf -> case Map.lookup prefix m of
      Just sv -> localVar sv
      Nothing -> PyNone
    STuple xs -> PyTuple (Array.mapWithIndex (\i s -> go (Array.snoc prefix (StepIdx i)) s) xs)
    SDict ps -> PyDict (map (\(Tuple k s) -> Tuple k (go (Array.snoc prefix (StepKey k)) s)) ps)

checkAllUsesSafe :: String -> StateShape -> Array PyStmt -> Boolean
checkAllUsesSafe pKey shape = all checkStmt
  where
  leafSet = Set.fromFoldable (shapePaths shape)
  checkStmt = case _ of
    PyDef d -> not (mentionsVarStmt pKey (PyDef d))
    PyAssign (PyVar (Qualified Nothing v)) rhs | identToString v == pKey ->
      case rhs of
        PyVar (Qualified Nothing r) | identToString r == pKey -> true
        _ -> checkExpr rhs
    PyAssign lhs rhs -> not (mentionsVarExpr pKey lhs) && checkExpr rhs
    PyReturn (Just (PyVar (Qualified Nothing v))) | identToString v == pKey -> true
    PyReturn (Just e) -> checkExpr e
    PyExprStmt e -> checkExpr e
    PyIf c t f -> checkExpr c && all checkStmt t && all checkStmt f
    PyWhile c b -> checkExpr c && all checkStmt b
    PyForRange v lo hi b ->
      identToString v /= pKey && checkExpr lo && checkExpr hi && all checkStmt b
    PyForIn v it b -> identToString v /= pKey && checkExpr it && all checkStmt b
    PyRaise e -> checkExpr e
    PyNonlocal ids -> not (any (\id_ -> identToString id_ == pKey) ids)
    _ -> true
  checkExpr e = case extractRootPath pKey e of
    Just path -> Set.member path leafSet
    Nothing -> case e of
      PyVar (Qualified Nothing v) -> identToString v /= pKey
      PyLambda _ b -> not (mentionsVarExpr pKey b)
      PyList xs -> all checkExpr xs
      PyTuple xs -> all checkExpr xs
      PyDict ps -> all (\(Tuple _ v) -> checkExpr v) ps
      PyDictUpdate b ps -> checkExpr b && all (\(Tuple _ v) -> checkExpr v) ps
      PyAttr x _ -> checkExpr x
      PyIndex a i -> checkExpr a && checkExpr i
      PyCall f xs -> checkExpr f && all checkExpr xs
      PyRuntimeCall _ xs -> all checkExpr xs
      PyUnary _ x -> checkExpr x
      PyBinary _ a b -> checkExpr a && checkExpr b
      PyTernary c t f -> checkExpr c && checkExpr t && checkExpr f
      PyTypeIs x _ -> checkExpr x
      _ -> true

extractRootPath :: String -> PyExpr -> Maybe (Array Step)
extractRootPath pKey = case _ of
  PyIndex base (PyInt i) -> map (\p -> Array.snoc p (StepIdx i)) (extractOrRoot pKey base)
  PyIndex base (PyStr k) -> map (\p -> Array.snoc p (StepKey k)) (extractOrRoot pKey base)
  _ -> Nothing

extractOrRoot :: String -> PyExpr -> Maybe (Array Step)
extractOrRoot pKey = case _ of
  PyVar (Qualified Nothing v) | identToString v == pKey -> Just []
  other -> extractRootPath pKey other

rewriteStmt :: String -> StateShape -> Map (Array Step) PyIdent -> PyStmt -> Array PyStmt
rewriteStmt pKey shape pathMap = case _ of
  PyAssign (PyVar (Qualified Nothing v)) rhs | identToString v == pKey ->
    case rhs of
      PyVar (Qualified Nothing r) | identToString r == pKey -> []
      _ -> emitShapeAssign pKey shape pathMap rhs
  PyAssign lhs rhs -> [ PyAssign (rwExpr lhs) (rwExpr rhs) ]
  PyReturn (Just (PyVar (Qualified Nothing v))) | identToString v == pKey ->
    [ PyReturn (Just (reconstructTree shape pathMap)) ]
  PyReturn (Just e) -> [ PyReturn (Just (rwExpr e)) ]
  PyExprStmt e -> [ PyExprStmt (rwExpr e) ]
  PyIf c t f ->
    [ PyIf (rwExpr c)
        (Array.concatMap (rewriteStmt pKey shape pathMap) t)
        (Array.concatMap (rewriteStmt pKey shape pathMap) f)
    ]
  PyWhile c b -> [ PyWhile (rwExpr c) (Array.concatMap (rewriteStmt pKey shape pathMap) b) ]
  PyForRange v lo hi b ->
    [ PyForRange v (rwExpr lo) (rwExpr hi) (Array.concatMap (rewriteStmt pKey shape pathMap) b) ]
  PyForIn v it b ->
    [ PyForIn v (rwExpr it) (Array.concatMap (rewriteStmt pKey shape pathMap) b) ]
  PyRaise e -> [ PyRaise (rwExpr e) ]
  other -> [ other ]
  where
  rwExpr = rewriteExpr pKey pathMap

emitShapeAssign :: String -> StateShape -> Map (Array Step) PyIdent -> PyExpr -> Array PyStmt
emitShapeAssign pKey shape pathMap rhs =
  let
    leaves = extractLeafExprs [] shape (rewriteExpr pKey pathMap rhs)
    resolved = Array.mapMaybe
      (\(Tuple p e) -> map (\sv -> Tuple sv e) (Map.lookup p pathMap))
      leaves
  in
    case resolved of
      [] -> []
      [ Tuple sv e ] -> [ PyAssign (localVar sv) e ]
      _ ->
        [ PyAssign
            (PyTuple (map (\(Tuple sv _) -> localVar sv) resolved))
            (PyTuple (map (\(Tuple _ e) -> e) resolved))
        ]

extractLeafExprs :: Array Step -> StateShape -> PyExpr -> Array (Tuple (Array Step) PyExpr)
extractLeafExprs prefix shape expr = case shape, expr of
  SLeaf, e -> [ Tuple prefix e ]
  STuple subs, PyTuple xs ->
    Array.concat
      ( Array.zipWith
          (\i (Tuple s x) -> extractLeafExprs (Array.snoc prefix (StepIdx i)) s x)
          (Array.range 0 (Array.length subs - 1))
          (Array.zip subs xs)
      )
  SDict subs, PyDict ps ->
    let
      pMap = Map.fromFoldable ps
    in
      Array.concat
        ( Array.mapMaybe
            ( \(Tuple k s) -> map (\e -> extractLeafExprs (Array.snoc prefix (StepKey k)) s e)
                (Map.lookup k pMap)
            )
            subs
        )
  sh, PyTernary c t f ->
    let
      lsT = extractLeafExprs prefix sh t
      lsF = extractLeafExprs prefix sh f
    in
      Array.zipWith (\(Tuple p et) (Tuple _ ef) -> Tuple p (PyTernary c et ef)) lsT lsF
  _, _ -> []

rewriteExpr :: String -> Map (Array Step) PyIdent -> PyExpr -> PyExpr
rewriteExpr pKey pathMap = go
  where
  go e = case extractRootPath pKey e of
    Just p -> case Map.lookup p pathMap of
      Just sv -> localVar sv
      Nothing -> e
    Nothing -> case e of
      PyList xs -> PyList (map go xs)
      PyTuple xs -> PyTuple (map go xs)
      PyDict ps -> PyDict (map (\(Tuple k v) -> Tuple k (go v)) ps)
      PyDictUpdate b ps -> PyDictUpdate (go b) (map (\(Tuple k v) -> Tuple k (go v)) ps)
      PyAttr x f -> PyAttr (go x) f
      PyIndex a i -> PyIndex (go a) (go i)
      PyCall f xs -> PyCall (go f) (map go xs)
      PyRuntimeCall h xs -> PyRuntimeCall h (map go xs)
      PyUnary op x -> PyUnary op (go x)
      PyBinary op a b -> PyBinary op (go a) (go b)
      PyTernary c t f -> PyTernary (go c) (go t) (go f)
      PyTypeIs x q -> PyTypeIs (go x) q
      other -> other

allocPathVars :: Set String -> String -> Array (Array Step) -> Map (Array Step) PyIdent
allocPathVars used0 pKey paths = (foldl step { acc: Map.empty, used: used0, idx: 0 } paths).acc
  where
  step st p =
    let
      name = freshName st.used ("_ns_" <> pKey <> "_" <> show st.idx)
    in
      { acc: Map.insert p (PyGenIdent name) st.acc, used: Set.insert name st.used, idx: st.idx + 1 }

freshName :: Set String -> String -> String
freshName used base = if not (Set.member base used) then base else go 1
  where
  go n =
    let
      cand = base <> "_" <> show n
    in
      if not (Set.member cand used) then cand else go (n + 1)

traverseMaybe :: forall a b. (a -> Maybe b) -> Array a -> Maybe (Array b)
traverseMaybe f = foldl
  ( \mb x -> do
      acc <- mb
      y <- f x
      pure (Array.snoc acc y)
  )
  (Just [])

collectNamesStmts :: Set String -> Array PyStmt -> Set String
collectNamesStmts acc stmts = foldl collectNamesStmt acc stmts

collectNamesStmt :: Set String -> PyStmt -> Set String
collectNamesStmt acc = case _ of
  PyDef d -> collectNamesStmts (Set.insert (identToString d.name) acc) d.body
  PyAssign l r -> collectNamesExpr (collectNamesExpr acc l) r
  PyReturn (Just e) -> collectNamesExpr acc e
  PyExprStmt e -> collectNamesExpr acc e
  PyIf c t f -> collectNamesStmts (collectNamesStmts (collectNamesExpr acc c) t) f
  PyWhile c b -> collectNamesStmts (collectNamesExpr acc c) b
  PyForRange v lo hi b ->
    collectNamesStmts (collectNamesExpr (collectNamesExpr (Set.insert (identToString v) acc) lo) hi)
      b
  PyForIn v it b -> collectNamesStmts (collectNamesExpr (Set.insert (identToString v) acc) it) b
  PyRaise e -> collectNamesExpr acc e
  _ -> acc

collectNamesExpr :: Set String -> PyExpr -> Set String
collectNamesExpr acc = case _ of
  PyVar (Qualified Nothing id_) -> Set.insert (identToString id_) acc
  PyList xs -> foldl collectNamesExpr acc xs
  PyTuple xs -> foldl collectNamesExpr acc xs
  PyDict ps -> foldl (\a (Tuple _ e) -> collectNamesExpr a e) acc ps
  PyDictUpdate b ps -> foldl (\a (Tuple _ e) -> collectNamesExpr a e) (collectNamesExpr acc b) ps
  PyAttr e _ -> collectNamesExpr acc e
  PyIndex a i -> collectNamesExpr (collectNamesExpr acc a) i
  PyCall f xs -> foldl collectNamesExpr (collectNamesExpr acc f) xs
  PyRuntimeCall _ xs -> foldl collectNamesExpr acc xs
  PyLambda _ b -> collectNamesExpr acc b
  PyUnary _ e -> collectNamesExpr acc e
  PyBinary _ a b -> collectNamesExpr (collectNamesExpr acc a) b
  PyTernary c t f -> collectNamesExpr (collectNamesExpr (collectNamesExpr acc c) t) f
  PyTypeIs e _ -> collectNamesExpr acc e
  _ -> acc

localVar :: PyIdent -> PyExpr
localVar = PyVar <<< Qualified Nothing
