-- | Straight-line known-tuple constant-tag propagation and non-escaping tuple
-- | temporary unpacking for Python AST blocks.
module Pypurs.PyPass.Peephole.TupleUnpack
  ( unpackAndFoldTags
  , collectMutatedStmts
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
import PureScript.Backend.Optimizer.CoreFn (Qualified(..))

-- | Straight-line scan over a block:
-- | 1. Propagate known constant tuple elements (e.g., constructor tags `v[0] = 1`).
-- | 2. Unpack non-escaping tuple temporaries `v = (e0, e1, ...)` into direct
-- |    scalars when `v` is only read via constant subscripts `v[k]`.
unpackAndFoldTags :: (PyExpr -> PyExpr) -> Set String -> Array PyStmt -> Array PyStmt
unpackAndFoldTags simpExpr mutated = go 0 Map.empty
  where
  go i known stmts
    | i >= Array.length stmts = stmts
    | otherwise = case Array.index stmts i of
        Nothing -> stmts
        Just stmt0 ->
          let
            stmt = applyKnownTagsStmt simpExpr known stmt0
            stmts' = fromMaybeArr (Array.updateAt i stmt stmts) stmts
          in
            case stmt of
              PyAssign (PyVar (Qualified Nothing vId)) (PyTuple elems) | not (Array.null elems) ->
                let
                  vKey = identToString vId
                  rest = Array.drop (i + 1) stmts'
                in
                  if canUnpackTuple vKey (Array.length elems) rest then
                    let
                      { pre, repl } = buildUnpackPlan mutated vKey elems rest
                      rest' = map (replaceSubscriptsStmt simpExpr vKey repl) rest
                      next = Array.take i stmts' <> pre <> rest'
                    in
                      go (i + Array.length pre) (Map.delete vKey known) next
                  else
                    let
                      tagMap = collectConstSlots elems
                      known1 =
                        if Map.isEmpty tagMap || Set.member vKey mutated then
                          Map.delete vKey known
                        else
                          Map.insert vKey tagMap known
                    in
                      go (i + 1) known1 stmts'
              PyAssign (PyVar (Qualified Nothing vId)) _ ->
                go (i + 1) (Map.delete (identToString vId) known) stmts'
              _ -> go (i + 1) known stmts'

fromMaybeArr :: forall a. Maybe a -> a -> a
fromMaybeArr (Just x) _ = x
fromMaybeArr Nothing d = d

collectConstSlots :: Array PyExpr -> Map Int PyExpr
collectConstSlots elems = (foldl step { idx: 0, m: Map.empty } elems).m
  where
  step st e =
    let
      m' = if isConstAtom e then Map.insert st.idx e st.m else st.m
    in
      { idx: st.idx + 1, m: m' }

isConstAtom :: PyExpr -> Boolean
isConstAtom = case _ of
  PyInt _ -> true
  PyBool _ -> true
  PyStr _ -> true
  PyNone -> true
  _ -> false

canUnpackTuple :: String -> Int -> Array PyStmt -> Boolean
canUnpackTuple vKey len rest =
  any (mentionsVarStmt vKey) rest && all (onlyConstSubStmt vKey len) rest

onlyConstSubStmt :: String -> Int -> PyStmt -> Boolean
onlyConstSubStmt key len = case _ of
  PyDef d -> not (mentionsVarStmt key (PyDef d))
  PyAssign (PyVar (Qualified Nothing v)) _ | identToString v == key -> false
  PyAssign l r -> not (mentionsVarExpr key l) && onlyConstSubExpr key len r
  PyReturn (Just e) -> onlyConstSubExpr key len e
  PyExprStmt e -> onlyConstSubExpr key len e
  PyIf c t f ->
    onlyConstSubExpr key len c && all (onlyConstSubStmt key len) t
      && all (onlyConstSubStmt key len) f
  PyWhile c b -> onlyConstSubExpr key len c && all (onlyConstSubStmt key len) b
  PyForRange v lo hi b ->
    identToString v /= key && onlyConstSubExpr key len lo && onlyConstSubExpr key len hi
      && all (onlyConstSubStmt key len) b
  PyForIn v it b ->
    identToString v /= key && onlyConstSubExpr key len it && all (onlyConstSubStmt key len) b
  PyRaise e -> onlyConstSubExpr key len e
  PyNonlocal ids -> not (any (\id_ -> identToString id_ == key) ids)
  _ -> true

onlyConstSubExpr :: String -> Int -> PyExpr -> Boolean
onlyConstSubExpr key len = go
  where
  go = case _ of
    PyIndex (PyVar (Qualified Nothing v)) (PyInt k) | identToString v == key -> k >= 0 && k < len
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

buildUnpackPlan
  :: Set String
  -> String
  -> Array PyExpr
  -> Array PyStmt
  -> { pre :: Array PyStmt, repl :: Map Int PyExpr }
buildUnpackPlan mutated vKey elems rest =
  let
    usedIdx = collectUsedIndicesStmts vKey rest
    res = foldl step { idx: 0, pre: [], repl: Map.empty } elems
    step st e =
      let
        k = st.idx
      in
        if not (Set.member k usedIdx) then
          if isPureDisc e then { idx: k + 1, pre: st.pre, repl: st.repl }
          else { idx: k + 1, pre: Array.snoc st.pre (PyExprStmt e), repl: st.repl }
        else if isImmutableReuse mutated e then
          { idx: k + 1, pre: st.pre, repl: Map.insert k e st.repl }
        else
          let
            tmp = PyVar (Qualified Nothing (PyGenIdent ("_ut_" <> vKey <> "_" <> show k)))
          in
            { idx: k + 1
            , pre: Array.snoc st.pre (PyAssign tmp e)
            , repl: Map.insert k tmp st.repl
            }
  in
    { pre: res.pre, repl: res.repl }

isImmutableReuse :: Set String -> PyExpr -> Boolean
isImmutableReuse mutated = case _ of
  PyVar (Qualified Nothing v) -> not (Set.member (identToString v) mutated)
  e -> isConstAtom e

isPureDisc :: PyExpr -> Boolean
isPureDisc = case _ of
  PyVar (Qualified Nothing _) -> true
  PyFloat _ -> true
  PyUnit -> true
  e -> isConstAtom e

collectUsedIndicesStmts :: String -> Array PyStmt -> Set Int
collectUsedIndicesStmts key = foldl goStmt Set.empty
  where
  goStmt acc = case _ of
    PyAssign l r -> goExpr (goExpr acc l) r
    PyReturn (Just e) -> goExpr acc e
    PyExprStmt e -> goExpr acc e
    PyIf c t f -> foldl goStmt (foldl goStmt (goExpr acc c) t) f
    PyWhile c b -> foldl goStmt (goExpr acc c) b
    PyForRange _ lo hi b -> foldl goStmt (goExpr (goExpr acc lo) hi) b
    PyForIn _ it b -> foldl goStmt (goExpr acc it) b
    PyRaise e -> goExpr acc e
    _ -> acc
  goExpr acc = case _ of
    PyIndex (PyVar (Qualified Nothing v)) (PyInt k) | identToString v == key -> Set.insert k acc
    PyList xs -> foldl goExpr acc xs
    PyTuple xs -> foldl goExpr acc xs
    PyDict ps -> foldl (\a (Tuple _ e) -> goExpr a e) acc ps
    PyDictUpdate b ps -> foldl (\a (Tuple _ e) -> goExpr a e) (goExpr acc b) ps
    PyAttr e _ -> goExpr acc e
    PyIndex a i -> goExpr (goExpr acc a) i
    PyCall f xs -> foldl goExpr (goExpr acc f) xs
    PyRuntimeCall _ xs -> foldl goExpr acc xs
    PyUnary _ e -> goExpr acc e
    PyBinary _ a b -> goExpr (goExpr acc a) b
    PyTernary c t f -> goExpr (goExpr (goExpr acc c) t) f
    PyTypeIs e _ -> goExpr acc e
    _ -> acc

replaceSubscriptsStmt :: (PyExpr -> PyExpr) -> String -> Map Int PyExpr -> PyStmt -> PyStmt
replaceSubscriptsStmt simpExpr key repl = case _ of
  PyAssign l r ->
    PyAssign (replaceSubscriptsExpr simpExpr key repl l)
      (replaceSubscriptsExpr simpExpr key repl r)
  PyReturn (Just e) -> PyReturn (Just (replaceSubscriptsExpr simpExpr key repl e))
  PyExprStmt e -> PyExprStmt (replaceSubscriptsExpr simpExpr key repl e)
  PyIf c t f ->
    PyIf (replaceSubscriptsExpr simpExpr key repl c)
      (map (replaceSubscriptsStmt simpExpr key repl) t)
      (map (replaceSubscriptsStmt simpExpr key repl) f)
  PyWhile c b ->
    PyWhile (replaceSubscriptsExpr simpExpr key repl c)
      (map (replaceSubscriptsStmt simpExpr key repl) b)
  PyForRange v lo hi b ->
    PyForRange v (replaceSubscriptsExpr simpExpr key repl lo)
      (replaceSubscriptsExpr simpExpr key repl hi)
      (map (replaceSubscriptsStmt simpExpr key repl) b)
  PyForIn v it b ->
    PyForIn v (replaceSubscriptsExpr simpExpr key repl it)
      (map (replaceSubscriptsStmt simpExpr key repl) b)
  PyRaise e -> PyRaise (replaceSubscriptsExpr simpExpr key repl e)
  other -> other

replaceSubscriptsExpr :: (PyExpr -> PyExpr) -> String -> Map Int PyExpr -> PyExpr -> PyExpr
replaceSubscriptsExpr simpExpr key repl = simpExpr <<< go
  where
  go = case _ of
    PyIndex (PyVar (Qualified Nothing v)) (PyInt k) | identToString v == key ->
      case Map.lookup k repl of
        Just e -> e
        Nothing -> PyIndex (PyVar (Qualified Nothing v)) (PyInt k)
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

applyKnownTagsStmt :: (PyExpr -> PyExpr) -> Map String (Map Int PyExpr) -> PyStmt -> PyStmt
applyKnownTagsStmt simpExpr known
  | Map.isEmpty known = identity
  | otherwise = case _ of
      PyAssign l r -> PyAssign l (applyKnownTagsExpr simpExpr known r)
      PyReturn (Just e) -> PyReturn (Just (applyKnownTagsExpr simpExpr known e))
      PyExprStmt e -> PyExprStmt (applyKnownTagsExpr simpExpr known e)
      PyIf c t f ->
        PyIf (applyKnownTagsExpr simpExpr known c)
          (map (applyKnownTagsStmt simpExpr known) t)
          (map (applyKnownTagsStmt simpExpr known) f)
      PyWhile c b ->
        PyWhile (applyKnownTagsExpr simpExpr known c) (map (applyKnownTagsStmt simpExpr known) b)
      PyForRange v lo hi b ->
        PyForRange v (applyKnownTagsExpr simpExpr known lo)
          (applyKnownTagsExpr simpExpr known hi)
          (map (applyKnownTagsStmt simpExpr known) b)
      PyForIn v it b ->
        PyForIn v (applyKnownTagsExpr simpExpr known it)
          (map (applyKnownTagsStmt simpExpr known) b)
      PyRaise e -> PyRaise (applyKnownTagsExpr simpExpr known e)
      other -> other

applyKnownTagsExpr :: (PyExpr -> PyExpr) -> Map String (Map Int PyExpr) -> PyExpr -> PyExpr
applyKnownTagsExpr simpExpr known = simpExpr <<< go
  where
  go = case _ of
    PyIndex (PyVar (Qualified Nothing v)) (PyInt k) ->
      case Map.lookup (identToString v) known >>= Map.lookup k of
        Just c -> c
        Nothing -> PyIndex (PyVar (Qualified Nothing v)) (PyInt k)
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

collectMutatedStmts :: Set String -> Array PyStmt -> Set String
collectMutatedStmts acc stmts = foldl collectMutatedStmt acc stmts

collectMutatedStmt :: Set String -> PyStmt -> Set String
collectMutatedStmt acc = case _ of
  PyAssign (PyVar (Qualified Nothing id_)) _ -> Set.insert (identToString id_) acc
  PyAssign (PyTuple xs) _ -> foldl addTarget acc xs
  PyIf _ t f -> collectMutatedStmts (collectMutatedStmts acc t) f
  PyWhile _ b -> collectMutatedStmts acc b
  PyForRange v _ _ b -> collectMutatedStmts (Set.insert (identToString v) acc) b
  PyForIn v _ b -> collectMutatedStmts (Set.insert (identToString v) acc) b
  _ -> acc
  where
  addTarget a = case _ of
    PyVar (Qualified Nothing id_) -> Set.insert (identToString id_) a
    _ -> a
