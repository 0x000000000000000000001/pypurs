-- | Pure Python AST loop optimizations:
-- | 1. ScalarInduction: closed-form affine/triangular Int32 TCO accumulators (guarded n >= 0).
-- | 2. ThunkFusion: iterative fusion for counted nested 0-arg thunk-chain loops (guarded n >= 0).
module Pypurs.PyPass.LoopOpt
  ( optimizeModule
  ) where

import Prelude

import Data.Array as Array
import Data.Foldable (foldl)
import Data.Maybe (Maybe(..))
import Data.Set (Set)
import Data.Set as Set
import Data.Tuple (Tuple(..))
import Pypurs.PyAst (PyBinaryOp(..), PyExpr(..), PyIdent(..), PyModule, PyStmt(..), identToString)
import PureScript.Backend.Optimizer.CoreFn (Qualified(..))

optimizeModule :: PyModule -> PyModule
optimizeModule mod = mod { decls = map (optStmt Set.empty) mod.decls }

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
      [ loop@(PyWhile (PyBool true) body) ] ->
        case tryScalarInduction body of
          Just fastStmt -> [ fastStmt, loop ]
          Nothing -> case tryThunkFusion used body of
            Just fastStmt -> [ fastStmt, loop ]
            Nothing -> case tryAdditiveCountLoop body of
              Just fastStmt -> [ fastStmt, loop ]
              Nothing -> recursed
      _ -> recursed

-- | Hoist Int32 wrap out of additive accumulator TCO loops `(n, acc)` when `n >= 0`:
-- |   if n == 0: return acc
-- |   (n, acc) = (i32(n - 1), i32(acc + delta(n)))
-- | becomes:
-- |   if n >= 0:
-- |       while n != 0:
-- |           acc = acc + delta(n)
-- |           n = n - 1
-- |       return i32(acc)
tryAdditiveCountLoop :: Array PyStmt -> Maybe PyStmt
tryAdditiveCountLoop body = case stripCont body of
  [ PyIf (PyBinary cmp (PyVar (Qualified Nothing nId)) (PyInt 0))
      [ PyReturn (Just (PyVar (Qualified Nothing accId))) ]
      []
  , PyAssign (PyTuple [ PyVar (Qualified Nothing nL), PyVar (Qualified Nothing accL) ])
      (PyTuple [ nNext, accNext ])
  ]
    | (cmp == PyEq || cmp == PyLte)
        && nId == nL
        && accId == accL
        && nId /= accId
        && isDecByOne nId nNext ->
        case matchAdditiveStep accId accNext of
          Just { op, delta }
            | not (Set.member (identToString accId) (exprRefs Set.empty delta)) ->
                let
                  nVar = PyVar (Qualified Nothing nId)
                  accVar = PyVar (Qualified Nothing accId)
                  cond =
                    if cmp == PyEq then PyBinary PyNeq nVar (PyInt 0)
                    else PyBinary PyGt nVar (PyInt 0)
                  fastLoop = PyWhile cond
                    [ PyAssign accVar (PyBinary op accVar delta)
                    , PyAssign nVar (PyBinary PySub nVar (PyInt 1))
                    ]
                in
                  Just
                    ( PyIf (PyBinary PyGte nVar (PyInt 0))
                        [ fastLoop, PyReturn (Just (inlineI32 accVar)) ]
                        []
                    )
          _ -> Nothing
  _ -> Nothing

matchAdditiveStep :: PyIdent -> PyExpr -> Maybe { op :: PyBinaryOp, delta :: PyExpr }
matchAdditiveStep accId expr = case unwrapI32Strict expr of
  Just (PyBinary PyAdd (PyVar (Qualified Nothing v)) d) | v == accId -> Just { op: PyAdd, delta: d }
  Just (PyBinary PyAdd d (PyVar (Qualified Nothing v))) | v == accId -> Just { op: PyAdd, delta: d }
  Just (PyBinary PySub (PyVar (Qualified Nothing v)) d) | v == accId -> Just { op: PySub, delta: d }
  _ -> Nothing

-- | Match counted affine/triangular Int32 TCO loop:
-- |   if n == 0: return acc
-- |   (n, acc) = (i32(n - 1), i32(acc + step))   -- or i32(acc + n)
tryScalarInduction :: Array PyStmt -> Maybe PyStmt
tryScalarInduction body = case stripCont body of
  [ PyIf (PyBinary cmp (PyVar (Qualified Nothing nId)) (PyInt 0))
      [ PyReturn (Just (PyVar (Qualified Nothing accId))) ]
      []
  , PyAssign (PyTuple [ PyVar (Qualified Nothing nL), PyVar (Qualified Nothing accL) ])
      (PyTuple [ nNext, accNext ])
  ]
    | (cmp == PyEq || cmp == PyLte)
        && nId == nL
        && accId == accL
        && nId /= accId
        && isDecByOne nId nNext ->
        let
          nKey = identToString nId
          accKey = identToString accId
        in
          case matchAffineAdd accId accNext of
            Just step ->
              let
                stepRefs = exprRefs Set.empty step
                nVar = PyVar (Qualified Nothing nId)
                accVar = PyVar (Qualified Nothing accId)
              in
                if not (Set.member nKey stepRefs) && not (Set.member accKey stepRefs) then
                  let
                    closed = inlineI32 (PyBinary PyAdd accVar (PyBinary PyMul nVar step))
                    guardOp = if isTotalStepAtom step then PyGte else PyGt
                  in
                    Just (PyIf (PyBinary guardOp nVar (PyInt 0)) [ PyReturn (Just closed) ] [])
                else case step of
                  PyVar (Qualified Nothing sv) | sv == nId ->
                    let
                      tri = PyBinary PyFloorDiv
                        (PyBinary PyMul nVar (PyBinary PyAdd nVar (PyInt 1)))
                        (PyInt 2)
                      closed = inlineI32 (PyBinary PyAdd accVar tri)
                    in
                      Just (PyIf (PyBinary PyGte nVar (PyInt 0)) [ PyReturn (Just closed) ] [])
                  _ -> Nothing
            Nothing -> Nothing
  _ -> Nothing

isTotalStepAtom :: PyExpr -> Boolean
isTotalStepAtom = case _ of
  PyInt _ -> true
  PyVar (Qualified Nothing _) -> true
  _ -> false

-- | Match counted nested 0-arg thunk-chain TCO loop:
-- |   if n == 0: return th
-- |   (n, th) = (i32(n - 1), (lambda th: (lambda u: body(th(UNIT))))(th))
tryThunkFusion :: Set String -> Array PyStmt -> Maybe PyStmt
tryThunkFusion used body = case stripCont body of
  [ PyIf (PyBinary cmp (PyVar (Qualified Nothing nId)) (PyInt 0))
      [ PyReturn (Just (PyVar (Qualified Nothing thId))) ]
      []
  , PyAssign (PyTuple [ PyVar (Qualified Nothing nL), PyVar (Qualified Nothing thL) ])
      (PyTuple [ nNext, thNext ])
  ]
    | (cmp == PyEq || cmp == PyLte)
        && nId == nL
        && thId == thL
        && nId /= thId
        && isDecByOne nId nNext ->
        case unwrapThunkStep thId thNext of
          Just { param, bodyExpr } ->
            let
              nKey = identToString nId
              thKey = identToString thId
              pKey = identToString param
              refs = exprRefs Set.empty bodyExpr
            in
              if
                Set.member nKey refs || pKey == nKey || pKey == thKey then Nothing
              else if
                countVarRefs thKey bodyExpr == 1
                  && countThunkCall thId bodyExpr == 1
                  && countUncondThunkCall thId bodyExpr == 1 then
                Just
                  (buildFusedThunk (Set.union used (Set.insert pKey refs)) nId thId param bodyExpr)
              else Nothing
          Nothing -> Nothing
  _ -> Nothing

buildFusedThunk :: Set String -> PyIdent -> PyIdent -> PyIdent -> PyExpr -> PyStmt
buildFusedThunk used0 nId thId param bodyExpr =
  let
    Tuple vId used1 = freshGenName used0 "_tv"
    Tuple kId used2 = freshGenName used1 "_tk"
    Tuple fusedId _ = freshGenName used2 "_fused"
    vVar = PyVar (Qualified Nothing vId)
    kVar = PyVar (Qualified Nothing kId)
    nVar = PyVar (Qualified Nothing nId)
    thVar = PyVar (Qualified Nothing thId)
    stepExpr = replaceThunkCall thId vVar bodyExpr
    affineStep = case matchAffineAdd vId stepExpr of
      Just step | not (Set.member (identToString vId) (exprRefs Set.empty step)) -> Just step
      _ -> Nothing
    guardOp = case affineStep of
      Just step | not (isTotalStepAtom step) -> PyGt
      _ -> PyGte
    fusedBody = case affineStep of
      Just step ->
        [ PyReturn
            (Just (inlineI32 (PyBinary PyAdd (PyCall thVar [ PyUnit ]) (PyBinary PyMul nVar step))))
        ]
      Nothing ->
        [ PyAssign vVar (PyCall thVar [ PyUnit ])
        , PyAssign kVar nVar
        , PyWhile (PyBinary PyGt kVar (PyInt 0))
            [ PyAssign vVar stepExpr, PyAssign kVar (PyBinary PySub kVar (PyInt 1)) ]
        , PyReturn (Just vVar)
        ]
    fusedDef = PyDef { name: fusedId, params: [ param ], body: fusedBody }
  in
    PyIf (PyBinary guardOp nVar (PyInt 0))
      [ fusedDef, PyReturn (Just (PyVar (Qualified Nothing fusedId))) ]
      []

freshGenName :: Set String -> String -> Tuple PyIdent (Set String)
freshGenName used base =
  if not (Set.member base used) then Tuple (PyGenIdent base) (Set.insert base used)
  else go 0
  where
  go n =
    let
      cand = base <> show n
    in
      if Set.member cand used then go (n + 1)
      else Tuple (PyGenIdent cand) (Set.insert cand used)

unwrapThunkStep :: PyIdent -> PyExpr -> Maybe { param :: PyIdent, bodyExpr :: PyExpr }
unwrapThunkStep thId = case _ of
  PyCall (PyLambda [ cap ] (PyLambda [ param ] bodyExpr)) [ PyVar (Qualified Nothing arg) ]
    | cap == thId && arg == thId -> Just { param, bodyExpr }
  PyLambda [ param ] bodyExpr -> Just { param, bodyExpr }
  _ -> Nothing

stripCont :: Array PyStmt -> Array PyStmt
stripCont stmts = case Array.unsnoc stmts of
  Just { init, last: PyContinue } -> init
  _ -> stmts

unwrapI32Strict :: PyExpr -> Maybe PyExpr
unwrapI32Strict = case _ of
  PyBinary PySub
    (PyBinary PyBitAnd (PyBinary PyAdd inner (PyRaw "0x80000000")) (PyRaw "0xFFFFFFFF"))
    (PyRaw "0x80000000") -> Just inner
  _ -> Nothing

inlineI32 :: PyExpr -> PyExpr
inlineI32 x =
  PyBinary PySub
    (PyBinary PyBitAnd (PyBinary PyAdd x (PyRaw "0x80000000")) (PyRaw "0xFFFFFFFF"))
    (PyRaw "0x80000000")

isDecByOne :: PyIdent -> PyExpr -> Boolean
isDecByOne id_ expr = case unwrapI32Strict expr of
  Just (PyBinary PySub (PyVar (Qualified Nothing v)) (PyInt 1)) -> v == id_
  Just (PyBinary PyAdd (PyVar (Qualified Nothing v)) (PyInt (-1))) -> v == id_
  _ -> false

matchAffineAdd :: PyIdent -> PyExpr -> Maybe PyExpr
matchAffineAdd accId expr = case unwrapI32Strict expr of
  Just (PyBinary PyAdd (PyVar (Qualified Nothing v)) step) | v == accId -> Just step
  Just (PyBinary PyAdd step (PyVar (Qualified Nothing v))) | v == accId -> Just step
  Just (PyBinary PySub (PyVar (Qualified Nothing v)) step) | v == accId -> Just
    (PyBinary PySub (PyInt 0) step)
  _ -> Nothing

countVarRefs :: String -> PyExpr -> Int
countVarRefs key = go
  where
  go = case _ of
    PyVar (Qualified Nothing id_) -> if identToString id_ == key then 1 else 0
    PyList xs -> foldl (\a x -> a + go x) 0 xs
    PyTuple xs -> foldl (\a x -> a + go x) 0 xs
    PyDict ps -> foldl (\a (Tuple _ x) -> a + go x) 0 ps
    PyDictUpdate b ps -> foldl (\a (Tuple _ x) -> a + go x) (go b) ps
    PyAttr e _ -> go e
    PyIndex e i -> go e + go i
    PyCall f xs -> foldl (\a x -> a + go x) (go f) xs
    PyRuntimeCall _ xs -> foldl (\a x -> a + go x) 0 xs
    PyLambda _ b -> go b
    PyUnary _ e -> go e
    PyBinary _ a b -> go a + go b
    PyTernary c t f -> go c + go t + go f
    PyTypeIs e _ -> go e
    _ -> 0

countThunkCall :: PyIdent -> PyExpr -> Int
countThunkCall thId = go
  where
  go = case _ of
    PyCall (PyVar (Qualified Nothing id_)) [ PyUnit ] | id_ == thId -> 1
    PyList xs -> foldl (\a x -> a + go x) 0 xs
    PyTuple xs -> foldl (\a x -> a + go x) 0 xs
    PyDict ps -> foldl (\a (Tuple _ x) -> a + go x) 0 ps
    PyDictUpdate b ps -> foldl (\a (Tuple _ x) -> a + go x) (go b) ps
    PyAttr e _ -> go e
    PyIndex e i -> go e + go i
    PyCall f xs -> foldl (\a x -> a + go x) (go f) xs
    PyRuntimeCall _ xs -> foldl (\a x -> a + go x) 0 xs
    PyLambda _ b -> go b
    PyUnary _ e -> go e
    PyBinary _ a b -> go a + go b
    PyTernary c t f -> go c + go t + go f
    PyTypeIs e _ -> go e
    _ -> 0

countUncondThunkCall :: PyIdent -> PyExpr -> Int
countUncondThunkCall thId = go
  where
  go = case _ of
    PyCall (PyVar (Qualified Nothing id_)) [ PyUnit ] | id_ == thId -> 1
    PyList xs -> foldl (\a x -> a + go x) 0 xs
    PyTuple xs -> foldl (\a x -> a + go x) 0 xs
    PyDict ps -> foldl (\a (Tuple _ x) -> a + go x) 0 ps
    PyDictUpdate b ps -> foldl (\a (Tuple _ x) -> a + go x) (go b) ps
    PyAttr e _ -> go e
    PyIndex e i -> go e + go i
    PyCall f xs -> foldl (\a x -> a + go x) (go f) xs
    PyRuntimeCall _ xs -> foldl (\a x -> a + go x) 0 xs
    PyLambda _ _ -> 0
    PyUnary _ e -> go e
    PyBinary PyAnd a _ -> go a
    PyBinary PyOr a _ -> go a
    PyBinary _ a b -> go a + go b
    PyTernary c _ _ -> go c
    PyTypeIs e _ -> go e
    _ -> 0

replaceThunkCall :: PyIdent -> PyExpr -> PyExpr -> PyExpr
replaceThunkCall thId repl = go
  where
  go = case _ of
    PyCall (PyVar (Qualified Nothing id_)) [ PyUnit ] | id_ == thId -> repl
    PyList xs -> PyList (map go xs)
    PyTuple xs -> PyTuple (map go xs)
    PyDict ps -> PyDict (map (\(Tuple k v) -> Tuple k (go v)) ps)
    PyDictUpdate b ps -> PyDictUpdate (go b) (map (\(Tuple k v) -> Tuple k (go v)) ps)
    PyAttr e f -> PyAttr (go e) f
    PyIndex e i -> PyIndex (go e) (go i)
    PyCall f xs -> PyCall (go f) (map go xs)
    PyRuntimeCall h xs -> PyRuntimeCall h (map go xs)
    PyLambda ps b -> PyLambda ps (go b)
    PyUnary op e -> PyUnary op (go e)
    PyBinary op a b -> PyBinary op (go a) (go b)
    PyTernary c t f -> PyTernary (go c) (go t) (go f)
    PyTypeIs e q -> PyTypeIs (go e) q
    other -> other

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
