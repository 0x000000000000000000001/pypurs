-- | General module-local leaf helper inliner for tiny single-expression
-- | capture-free Python functions (e.g., bounds-checked array peekers).
module Pypurs.PyPass.InlineLeaf
  ( inlineModule
  ) where

import Prelude

import Data.Array as Array
import Data.Foldable (all, foldl)
import Data.Map (Map)
import Data.Map as Map
import Data.Maybe (Maybe(..))
import Data.Set (Set)
import Data.Set as Set
import Data.Tuple (Tuple(..))
import Pypurs.PyAst (PyExpr(..), PyIdent(..), PyModule, PyStmt(..), identToString)
import PureScript.Backend.Optimizer.CoreFn (Qualified(..))

type LeafFn =
  { params :: Array String
  , body :: PyExpr
  }

maxBodyNodes :: Int
maxBodyNodes = 24

maxInlinesPerFn :: Int
maxInlinesPerFn = 32

inlineModule :: PyModule -> PyModule
inlineModule mod =
  let
    leaves = collectLeaves mod.decls
  in
    if Map.isEmpty leaves then mod
    else mod { decls = map (inlineTopStmt leaves) mod.decls }

collectLeaves :: Array PyStmt -> Map String LeafFn
collectLeaves decls =
  let
    res = foldl step { leaves: Map.empty, blocked: Set.empty } decls
  in
    removeShadowed res.blocked res.leaves
  where
  step st = case _ of
    PyDef d ->
      let
        fnKey = identToString d.name
      in
        if Map.member fnKey st.leaves then
          st { blocked = Set.insert fnKey st.blocked }
        else case d.body of
          [ PyReturn (Just body) ] | not (Array.null d.params) ->
            let
              paramKeys = map identToString d.params
              paramSet = Set.fromFoldable paramKeys
            in
              if
                Set.size paramSet == Array.length paramKeys
                  && exprNodes body <= maxBodyNodes
                  && not (hasLambda body)
                  && freeLocalsOnly paramSet body
                  && not (Set.member fnKey paramSet) then
                st { leaves = Map.insert fnKey { params: paramKeys, body } st.leaves }
              else st { blocked = Set.insert fnKey st.blocked }
          _ -> st { blocked = Set.insert fnKey st.blocked }
    PyAssign lhs _ -> st { blocked = collectBoundLhs st.blocked lhs }
    PyClass c -> st { blocked = Set.insert (identToString c.name) st.blocked }
    _ -> st

inlineTopStmt :: Map String LeafFn -> PyStmt -> PyStmt
inlineTopStmt leaves = case _ of
  PyDef d ->
    let
      allowed = removeShadowed (collectDefShadowed d) leaves
      used0 = collectStmtNames Set.empty (PyDef d)
      res = inlineBlock allowed { nextId: 0, count: 0, used: used0 } d.body
    in
      PyDef (d { body = res.stmts })
  other -> other

type InlState =
  { nextId :: Int
  , count :: Int
  , used :: Set String
  }

inlineBlock
  :: Map String LeafFn -> InlState -> Array PyStmt -> { stmts :: Array PyStmt, st :: InlState }
inlineBlock leaves st0 = foldl step { stmts: [], st: st0 }
  where
  step acc stmt =
    let
      r = inlineStmt leaves acc.st stmt
    in
      { stmts: acc.stmts <> r.stmts, st: r.st }

inlineStmt :: Map String LeafFn -> InlState -> PyStmt -> { stmts :: Array PyStmt, st :: InlState }
inlineStmt leaves st = case _ of
  PyDef d ->
    let
      allowed = removeShadowed (collectDefShadowed d) leaves
      r = inlineBlock allowed st d.body
    in
      { stmts: [ PyDef (d { body = r.stmts }) ], st: r.st }
  PyAssign lhs (PyCall (PyVar (Qualified Nothing fnId)) args)
    | st.count < maxInlinesPerFn
    , Just leaf <- Map.lookup (identToString fnId) leaves
    , Array.length args == Array.length leaf.params ->
        let
          r = expandCall st leaf args
        in
          { stmts: r.pre <> [ PyAssign lhs r.expr ], st: r.st }
  PyReturn (Just (PyCall (PyVar (Qualified Nothing fnId)) args))
    | st.count < maxInlinesPerFn
    , Just leaf <- Map.lookup (identToString fnId) leaves
    , Array.length args == Array.length leaf.params ->
        let
          r = expandCall st leaf args
        in
          { stmts: r.pre <> [ PyReturn (Just r.expr) ], st: r.st }
  PyIf c t f ->
    let
      rt = inlineBlock leaves st t
      rf = inlineBlock leaves rt.st f
    in
      { stmts: [ PyIf c rt.stmts rf.stmts ], st: rf.st }
  PyWhile c b ->
    let
      rb = inlineBlock leaves st b
    in
      { stmts: [ PyWhile c rb.stmts ], st: rb.st }
  PyForRange v lo hi b ->
    let
      rb = inlineBlock leaves st b
    in
      { stmts: [ PyForRange v lo hi rb.stmts ], st: rb.st }
  PyForIn v it b ->
    let
      rb = inlineBlock leaves st b
    in
      { stmts: [ PyForIn v it rb.stmts ], st: rb.st }
  other -> { stmts: [ other ], st }

expandCall
  :: InlState
  -> LeafFn
  -> Array PyExpr
  -> { pre :: Array PyStmt, expr :: PyExpr, st :: InlState }
expandCall st0 leaf args =
  let
    bound = foldl bindArg { pre: [], subst: Map.empty, st: st0 } (Array.zip leaf.params args)
    body' = substExpr bound.subst leaf.body
  in
    { pre: bound.pre, expr: body', st: bound.st { count = bound.st.count + 1 } }
  where
  bindArg acc (Tuple paramKey argExpr) =
    if isAtomic argExpr then
      acc { subst = Map.insert paramKey argExpr acc.subst }
    else
      let
        Tuple tmpId st1 = allocTemp acc.st
      in
        { pre: Array.snoc acc.pre (PyAssign (PyVar (Qualified Nothing tmpId)) argExpr)
        , subst: Map.insert paramKey (PyVar (Qualified Nothing tmpId)) acc.subst
        , st: st1
        }

allocTemp :: InlState -> Tuple PyIdent InlState
allocTemp st = go st.nextId
  where
  go n =
    let
      name = "_il" <> show n
    in
      if Set.member name st.used then go (n + 1)
      else Tuple (PyGenIdent name) (st { nextId = n + 1, used = Set.insert name st.used })

isAtomic :: PyExpr -> Boolean
isAtomic = case _ of
  PyVar (Qualified Nothing _) -> true
  PyInt _ -> true
  PyFloat _ -> true
  PyStr _ -> true
  PyBool _ -> true
  PyNone -> true
  PyUnit -> true
  _ -> false

substExpr :: Map String PyExpr -> PyExpr -> PyExpr
substExpr subst = go
  where
  go = case _ of
    PyVar (Qualified Nothing id_) -> case Map.lookup (identToString id_) subst of
      Just repl -> repl
      Nothing -> PyVar (Qualified Nothing id_)
    PyList xs -> PyList (map go xs)
    PyTuple xs -> PyTuple (map go xs)
    PyDict ps -> PyDict (map (\(Tuple k v) -> Tuple k (go v)) ps)
    PyDictUpdate b ps -> PyDictUpdate (go b) (map (\(Tuple k v) -> Tuple k (go v)) ps)
    PyAttr e f -> PyAttr (go e) f
    PyIndex a i -> PyIndex (go a) (go i)
    PyCall f xs -> PyCall (go f) (map go xs)
    PyRuntimeCall h xs -> PyRuntimeCall h (map go xs)
    PyUnary op e -> PyUnary op (go e)
    PyBinary op a b -> PyBinary op (go a) (go b)
    PyTernary c t f -> PyTernary (go c) (go t) (go f)
    PyTypeIs e q -> PyTypeIs (go e) q
    other -> other

exprNodes :: PyExpr -> Int
exprNodes = go
  where
  go = case _ of
    PyList xs -> 1 + foldl (\a x -> a + go x) 0 xs
    PyTuple xs -> 1 + foldl (\a x -> a + go x) 0 xs
    PyDict ps -> 1 + foldl (\a (Tuple _ x) -> a + go x) 0 ps
    PyDictUpdate b ps -> 1 + go b + foldl (\a (Tuple _ x) -> a + go x) 0 ps
    PyAttr e _ -> 1 + go e
    PyIndex a i -> 1 + go a + go i
    PyCall f xs -> 1 + go f + foldl (\a x -> a + go x) 0 xs
    PyRuntimeCall _ xs -> 1 + foldl (\a x -> a + go x) 0 xs
    PyLambda _ b -> 100 + go b
    PyUnary _ e -> 1 + go e
    PyBinary _ a b -> 1 + go a + go b
    PyTernary c t f -> 1 + go c + go t + go f
    PyTypeIs e _ -> 1 + go e
    _ -> 1

hasLambda :: PyExpr -> Boolean
hasLambda = go
  where
  go = case _ of
    PyLambda _ _ -> true
    PyList xs -> Array.any go xs
    PyTuple xs -> Array.any go xs
    PyDict ps -> Array.any (\(Tuple _ x) -> go x) ps
    PyDictUpdate b ps -> go b || Array.any (\(Tuple _ x) -> go x) ps
    PyAttr e _ -> go e
    PyIndex a i -> go a || go i
    PyCall f xs -> go f || Array.any go xs
    PyRuntimeCall _ xs -> Array.any go xs
    PyUnary _ e -> go e
    PyBinary _ a b -> go a || go b
    PyTernary c t f -> go c || go t || go f
    PyTypeIs e _ -> go e
    _ -> false

freeLocalsOnly :: Set String -> PyExpr -> Boolean
freeLocalsOnly params = go
  where
  go = case _ of
    PyVar (Qualified Nothing id_) -> Set.member (identToString id_) params
    PyList xs -> all go xs
    PyTuple xs -> all go xs
    PyDict ps -> all (\(Tuple _ x) -> go x) ps
    PyDictUpdate b ps -> go b && all (\(Tuple _ x) -> go x) ps
    PyAttr e _ -> go e
    PyIndex a i -> go a && go i
    PyCall f xs -> go f && all go xs
    PyRuntimeCall _ xs -> all go xs
    PyLambda _ _ -> false
    PyUnary _ e -> go e
    PyBinary _ a b -> go a && go b
    PyTernary c t f -> go c && go t && go f
    PyTypeIs e _ -> go e
    _ -> true

removeShadowed :: Set String -> Map String LeafFn -> Map String LeafFn
removeShadowed names leaves = foldl (flip Map.delete) leaves names

collectDefShadowed
  :: { name :: PyIdent, params :: Array PyIdent, body :: Array PyStmt } -> Set String
collectDefShadowed d =
  collectBoundStmts
    (foldl (\a p -> Set.insert (identToString p) a) (Set.singleton (identToString d.name)) d.params)
    d.body

collectBoundStmts :: Set String -> Array PyStmt -> Set String
collectBoundStmts acc stmts = foldl collectBoundStmt acc stmts

collectBoundStmt :: Set String -> PyStmt -> Set String
collectBoundStmt acc = case _ of
  PyDef d -> Set.insert (identToString d.name) acc
  PyClass c -> Set.insert (identToString c.name) acc
  PyAssign lhs _ -> collectBoundLhs acc lhs
  PyIf _ t f -> collectBoundStmts (collectBoundStmts acc t) f
  PyWhile _ b -> collectBoundStmts acc b
  PyForRange v _ _ b -> collectBoundStmts (Set.insert (identToString v) acc) b
  PyForIn v _ b -> collectBoundStmts (Set.insert (identToString v) acc) b
  PyNonlocal ids -> foldl (\a id_ -> Set.insert (identToString id_) a) acc ids
  _ -> acc

collectBoundLhs :: Set String -> PyExpr -> Set String
collectBoundLhs acc = case _ of
  PyVar (Qualified Nothing id_) -> Set.insert (identToString id_) acc
  PyTuple xs -> foldl collectBoundLhs acc xs
  PyList xs -> foldl collectBoundLhs acc xs
  _ -> acc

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
