-- | Pure Python AST pass that scalarizes/updates uniquely owned TCO record
-- | accumulators in place after cloning the updated dict spine once on entry,
-- | preserving full caller immutability and read-before-write semantics.
module Pypurs.PyPass.TcoRecordOpt
  ( optimizeModule
  ) where

import Prelude

import Data.Array as Array
import Data.Foldable (all, foldl)
import Data.Maybe (Maybe(..))
import Data.Set (Set)
import Data.Set as Set
import Data.Tuple (Tuple(..))
import Pypurs.PyAst (PyExpr(..), PyIdent(..), PyModule, PyStmt(..), identToString)
import Pypurs.PyPass.TcoRecordOpt.NestedState (optimizeNestedState)
import Pypurs.PyPass.TcoRecordOpt.WhileDict (optimizeWhileDicts)
import PureScript.Backend.Optimizer.CoreFn (Qualified(..))

optimizeModule :: PyModule -> PyModule
optimizeModule mod =
  mod { decls = optimizeNestedState (optimizeWhileDicts (map (optStmt Set.empty) mod.decls)) }

optStmt :: Set String -> PyStmt -> PyStmt
optStmt outerUsed = case _ of
  PyDef d ->
    let
      used = collectStmtNames outerUsed (PyDef d)
    in
      PyDef (d { body = optBlock used d.body })
  PyIf c t f -> PyIf c (map (optStmt outerUsed) t) (map (optStmt outerUsed) f)
  PyWhile c b -> PyWhile c (map (optStmt outerUsed) b)
  PyForRange v lo hi b -> PyForRange v lo hi (map (optStmt outerUsed) b)
  PyForIn v it b -> PyForIn v it (map (optStmt outerUsed) b)
  other -> other

optBlock :: Set String -> Array PyStmt -> Array PyStmt
optBlock used stmts =
  let
    recursed = map (optStmt used) stmts
  in
    case recursed of
      [ PyWhile (PyBool true) body ] -> case tryOptimizeRecordLoop used body of
        Just replacement -> replacement
        Nothing -> recursed
      _ -> recursed

type LeafUpdate =
  { path :: Array String
  , expr :: PyExpr
  }

data CloneTree = CloneNode (Array (Tuple String CloneTree))

tryOptimizeRecordLoop :: Set String -> Array PyStmt -> Maybe (Array PyStmt)
tryOptimizeRecordLoop used body = case stripCont body of
  [ PyIf cond [ PyReturn (Just (PyVar (Qualified Nothing recId))) ] []
  , PyAssign (PyVar (Qualified Nothing rL)) recUpdate
  ]
    | rL == recId -> buildOptimizedLoop used cond recId recUpdate []
  [ PyIf cond [ PyReturn (Just (PyVar (Qualified Nothing recId))) ] []
  , PyAssign (PyTuple lhsSlots) (PyTuple rhsSlots)
  ]
    | Array.length lhsSlots == Array.length rhsSlots && Array.length lhsSlots >= 2 -> do
        slots <- extractSlotPairs lhsSlots rhsSlots
        { recUpdate, others } <- partitionRecSlot recId slots
        buildOptimizedLoop used cond recId recUpdate others
  _ -> Nothing

extractSlotPairs :: Array PyExpr -> Array PyExpr -> Maybe (Array (Tuple PyIdent PyExpr))
extractSlotPairs lhs rhs = do
  ids <- foldl step (Just []) lhs
  if Set.size (Set.fromFoldable (map identToString ids)) /= Array.length ids then Nothing
  else Just (Array.zip ids rhs)
  where
  step mbAcc = case _ of
    PyVar (Qualified Nothing id_) -> map (\acc -> Array.snoc acc id_) mbAcc
    _ -> Nothing

partitionRecSlot
  :: PyIdent
  -> Array (Tuple PyIdent PyExpr)
  -> Maybe { recUpdate :: PyExpr, others :: Array (Tuple PyIdent PyExpr) }
partitionRecSlot recId slots =
  case Array.find (\(Tuple id_ _) -> id_ == recId) slots of
    Nothing -> Nothing
    Just (Tuple _ recUpdate) ->
      Just { recUpdate, others: Array.filter (\(Tuple id_ _) -> id_ /= recId) slots }

buildOptimizedLoop
  :: Set String
  -> PyExpr
  -> PyIdent
  -> PyExpr
  -> Array (Tuple PyIdent PyExpr)
  -> Maybe (Array PyStmt)
buildOptimizedLoop used cond recId recUpdate others = do
  let recKey = identToString recId
  let recVar = PyVar (Qualified Nothing recId)
  { cloneTree, leaves } <- extractUpdates recVar [] recUpdate
  let mutPrefixes = mutatedPrefixes [] cloneTree
  if
    Array.null leaves
      || not (onlySafeFieldReads recKey mutPrefixes cond)
      || not (all (\(Tuple _ e) -> onlySafeFieldReads recKey mutPrefixes e) others)
      || not (all (\lu -> onlySafeFieldReads recKey mutPrefixes lu.expr) leaves) then Nothing
  else
    let
      cloneExpr = buildCloneExpr recVar cloneTree
      tempIds = allocRuTemps used (Array.length leaves)
      tempAssigns = Array.zipWith (\tid lu -> PyAssign (localVar tid) lu.expr) tempIds leaves
      otherAssigns = case others of
        [] -> []
        [ Tuple kL kNext ] -> [ PyAssign (localVar kL) kNext ]
        ps ->
          [ PyAssign
              (PyTuple (map (\(Tuple kL _) -> localVar kL) ps))
              (PyTuple (map (\(Tuple _ kNext) -> kNext) ps))
          ]
      inPlaceWrites =
        Array.zipWith (\tid lu -> PyAssign (pathExpr recVar lu.path) (localVar tid)) tempIds leaves
      fastLoop = PyWhile (PyBool true)
        ( tempAssigns
            <> otherAssigns
            <> inPlaceWrites
            <> [ PyIf cond [ PyReturn (Just recVar) ] [] ]
        )
    in
      Just
        [ PyIf cond [ PyReturn (Just recVar) ] []
        , PyAssign recVar cloneExpr
        , fastLoop
        ]

allocRuTemps :: Set String -> Int -> Array PyIdent
allocRuTemps used0 count = go 0 0 used0 []
  where
  go done n used acc
    | done >= count = acc
    | otherwise =
        let
          name = "_ru" <> show n
        in
          if Set.member name used then go done (n + 1) used acc
          else go (done + 1) (n + 1) (Set.insert name used) (Array.snoc acc (PyGenIdent name))

-- | Extract nested `{**base, k: v, ...}` updates anchored strictly at `expectedBase`.
extractUpdates
  :: PyExpr
  -> Array String
  -> PyExpr
  -> Maybe { cloneTree :: CloneTree, leaves :: Array LeafUpdate }
extractUpdates expectedBase path = case _ of
  PyDictUpdate base pairs
    | samePath expectedBase base
    , not (Array.null pairs)
    , Set.size (Set.fromFoldable (map (\(Tuple k _) -> k) pairs)) == Array.length pairs ->
        foldl step (Just { children: [], leaves: [] }) pairs <#> \acc ->
          { cloneTree: CloneNode acc.children, leaves: acc.leaves }
  _ -> Nothing
  where
  step mbAcc (Tuple key val) = do
    acc <- mbAcc
    let nextPath = Array.snoc path key
    let nextBase = PyIndex expectedBase (PyStr key)
    case val of
      PyDictUpdate b _ | samePath nextBase b -> do
        sub <- extractUpdates nextBase nextPath val
        pure
          { children: Array.snoc acc.children (Tuple key sub.cloneTree)
          , leaves: acc.leaves <> sub.leaves
          }
      _ ->
        pure
          { children: acc.children
          , leaves: Array.snoc acc.leaves { path: nextPath, expr: val }
          }

buildCloneExpr :: PyExpr -> CloneTree -> PyExpr
buildCloneExpr base (CloneNode children) =
  if Array.null children then PyCall (PyAttr base "copy") []
  else
    PyDictUpdate base
      (map (\(Tuple k sub) -> Tuple k (buildCloneExpr (PyIndex base (PyStr k)) sub)) children)

pathExpr :: PyExpr -> Array String -> PyExpr
pathExpr base = foldl (\e k -> PyIndex e (PyStr k)) base

samePath :: PyExpr -> PyExpr -> Boolean
samePath a b = case a, b of
  PyVar (Qualified Nothing x), PyVar (Qualified Nothing y) -> x == y
  PyIndex p1 (PyStr k1), PyIndex p2 (PyStr k2) -> k1 == k2 && samePath p1 p2
  _, _ -> false

-- | Collect every dict path mutated in place (`[]` for the root record plus
-- | every nested sub-dict in `cloneTree`). Reading any such path as a value
-- | would alias a mutable dict and must fall back to immutable copy.
mutatedPrefixes :: Array String -> CloneTree -> Set (Array String)
mutatedPrefixes prefix (CloneNode children) =
  foldl
    (\acc (Tuple k sub) -> Set.union acc (mutatedPrefixes (Array.snoc prefix k) sub))
    (Set.singleton prefix)
    children

-- | Verify `recKey` only appears inside safe field-read chains (never escaping
-- | the root record or any interior sub-dict mutated in place by `cloneTree`).
onlySafeFieldReads :: String -> Set (Array String) -> PyExpr -> Boolean
onlySafeFieldReads key mutPrefixes = go
  where
  go expr = case extractRecPath key expr of
    Just path -> not (Set.member path mutPrefixes)
    Nothing -> case expr of
      PyVar (Qualified Nothing id_) -> identToString id_ /= key
      PyIndex base ix -> go base && go ix
      PyList xs -> all go xs
      PyTuple xs -> all go xs
      PyDict ps -> all (\(Tuple _ v) -> go v) ps
      PyDictUpdate b ps -> go b && all (\(Tuple _ v) -> go v) ps
      PyAttr e _ -> go e
      PyCall f xs -> go f && all go xs
      PyRuntimeCall _ xs -> all go xs
      PyLambda _ b -> not (mentionsVar key b)
      PyUnary _ e -> go e
      PyBinary _ a b -> go a && go b
      PyTernary c t f -> go c && go t && go f
      PyTypeIs e _ -> go e
      _ -> true

extractRecPath :: String -> PyExpr -> Maybe (Array String)
extractRecPath key = case _ of
  PyVar (Qualified Nothing id_) | identToString id_ == key -> Just []
  PyIndex base (PyStr k) -> map (\p -> Array.snoc p k) (extractRecPath key base)
  _ -> Nothing

mentionsVar :: String -> PyExpr -> Boolean
mentionsVar key expr = Set.member key (exprRefs Set.empty expr)

collectStmtNames :: Set String -> PyStmt -> Set String
collectStmtNames acc = case _ of
  PyDef d ->
    foldl collectStmtNames
      ( foldl (\a p -> Set.insert (identToString p) a) (Set.insert (identToString d.name) acc)
          d.params
      )
      d.body
  PyAssign l r -> exprRefs (exprRefs acc l) r
  PyReturn (Just e) -> exprRefs acc e
  PyExprStmt e -> exprRefs acc e
  PyIf c t f -> foldl collectStmtNames (foldl collectStmtNames (exprRefs acc c) t) f
  PyWhile c b -> foldl collectStmtNames (exprRefs acc c) b
  PyForRange v lo hi b ->
    foldl collectStmtNames (exprRefs (exprRefs (Set.insert (identToString v) acc) lo) hi) b
  PyForIn v it b -> foldl collectStmtNames (exprRefs (Set.insert (identToString v) acc) it) b
  PyRaise e -> exprRefs acc e
  PyNonlocal ids -> foldl (\a id_ -> Set.insert (identToString id_) a) acc ids
  _ -> acc

exprRefs :: Set String -> PyExpr -> Set String
exprRefs acc = case _ of
  PyVar (Qualified Nothing id_) -> Set.insert (identToString id_) acc
  PyList xs -> foldl exprRefs acc xs
  PyTuple xs -> foldl exprRefs acc xs
  PyDict ps -> foldl (\a (Tuple _ x) -> exprRefs a x) acc ps
  PyDictUpdate b ps -> foldl (\a (Tuple _ x) -> exprRefs a x) (exprRefs acc b) ps
  PyAttr e _ -> exprRefs acc e
  PyIndex e i -> exprRefs (exprRefs acc e) i
  PyCall f xs -> foldl exprRefs (exprRefs acc f) xs
  PyRuntimeCall _ xs -> foldl exprRefs acc xs
  PyLambda ps b -> foldl (\a p -> Set.insert (identToString p) a) (exprRefs acc b) ps
  PyUnary _ e -> exprRefs acc e
  PyBinary _ a b -> exprRefs (exprRefs acc a) b
  PyTernary c t f -> exprRefs (exprRefs (exprRefs acc c) t) f
  PyTypeIs e _ -> exprRefs acc e
  _ -> acc

stripCont :: Array PyStmt -> Array PyStmt
stripCont stmts = case Array.unsnoc stmts of
  Just { init, last: PyContinue } -> init
  _ -> stmts

localVar :: PyIdent -> PyExpr
localVar = PyVar <<< Qualified Nothing
