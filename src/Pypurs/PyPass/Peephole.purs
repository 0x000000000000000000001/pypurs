-- | General semantics-preserving Python AST peephole pass:
-- | 1. Exact IEEE-754 boolean/comparison simplifications and constant folding.
-- | 2. 3-way `compare`/`min`/`max` fusion via `Peephole.Compare`.
-- | 3. Straight-line known-tuple constant-tag folding and non-escaping tuple
-- |    unpacking via `Peephole.TupleUnpack`.
module Pypurs.PyPass.Peephole
  ( optimizeModule
  ) where

import Prelude

import Data.Array as Array
import Data.Maybe (Maybe(..))
import Data.Set (Set)
import Data.Set as Set
import Data.String.CodePoints as SCP
import Data.Tuple (Tuple(..))
import Pypurs.PyAst (PyBinaryOp(..), PyExpr(..), PyModule, PyStmt(..), PyUnaryOp(..))
import Pypurs.PyPass.Peephole.Compare (eqAtom, fuseCompareBlock)
import Pypurs.PyPass.Peephole.TupleUnpack (collectMutatedStmts, unpackAndFoldTags)

optimizeModule :: PyModule -> PyModule
optimizeModule mod = mod { decls = map optTopStmt mod.decls }

optTopStmt :: PyStmt -> PyStmt
optTopStmt = case _ of
  PyDef d -> PyDef (d { body = optBlock (collectMutatedStmts Set.empty d.body) d.body })
  PyIf c t f -> PyIf (simpExpr c) (map optTopStmt t) (map optTopStmt f)
  PyWhile c b -> PyWhile (simpExpr c) (map optTopStmt b)
  PyForRange v lo hi b -> PyForRange v (simpExpr lo) (simpExpr hi) (map optTopStmt b)
  PyForIn v it b -> PyForIn v (simpExpr it) (map optTopStmt b)
  other -> other

optBlock :: Set String -> Array PyStmt -> Array PyStmt
optBlock mutated stmts0 =
  let
    descended = Array.concatMap (optStmt mutated) stmts0
    unpacked = unpackAndFoldTags simpExpr mutated descended
    fused = fuseCompareBlock unpacked
    simplified = Array.concatMap simplifyControlStmt fused
  in
    elimComplementaryNullGuard simplified

elimComplementaryNullGuard :: Array PyStmt -> Array PyStmt
elimComplementaryNullGuard = go 0
  where
  go i stmts
    | i + 1 >= Array.length stmts = stmts
    | otherwise = case Array.index stmts i, Array.index stmts (i + 1) of
        Just (PyIf c1 t1 []), Just (PyIf c2 t2 [])
          | blockAlwaysExits t1 && isComplementaryNullCheck c1 c2 ->
              let
                tailRest = if blockAlwaysExits t2 then [] else Array.drop (i + 2) stmts
                next = Array.take (i + 1) stmts <> t2 <> tailRest
              in
                go (i + 1) next
        _, _ -> go (i + 1) stmts

blockAlwaysExits :: Array PyStmt -> Boolean
blockAlwaysExits stmts = case Array.last stmts of
  Just (PyReturn _) -> true
  Just PyBreak -> true
  Just PyContinue -> true
  Just (PyRaise _) -> true
  _ -> false

isComplementaryNullCheck :: PyExpr -> PyExpr -> Boolean
isComplementaryNullCheck a b = case a, b of
  PyBinary PyIs x1 PyNone, PyBinary PyIsNot x2 PyNone -> eqAtom x1 x2
  PyBinary PyIsNot x1 PyNone, PyBinary PyIs x2 PyNone -> eqAtom x1 x2
  _, _ -> false

optStmt :: Set String -> PyStmt -> Array PyStmt
optStmt mutated = case _ of
  PyDef d -> [ PyDef (d { body = optBlock (collectMutatedStmts Set.empty d.body) d.body }) ]
  PyAssign lhs rhs -> [ PyAssign (simpExpr lhs) (simpExpr rhs) ]
  PyReturn (Just e) -> [ PyReturn (Just (simpExpr e)) ]
  PyExprStmt e -> [ PyExprStmt (simpExpr e) ]
  PyIf c t f ->
    simplifyControlStmt (PyIf (simpExpr c) (optBlock mutated t) (optBlock mutated f))
  PyWhile c b -> [ PyWhile (simpExpr c) (optBlock mutated b) ]
  PyForRange v lo hi b -> [ PyForRange v (simpExpr lo) (simpExpr hi) (optBlock mutated b) ]
  PyForIn v it b -> [ PyForIn v (simpExpr it) (optBlock mutated b) ]
  PyRaise e -> [ PyRaise (simpExpr e) ]
  other -> [ other ]

simplifyControlStmt :: PyStmt -> Array PyStmt
simplifyControlStmt = case _ of
  PyIf (PyBool true) t _ -> t
  PyIf (PyBool false) _ f -> f
  other -> [ other ]

simpExpr :: PyExpr -> PyExpr
simpExpr = case _ of
  PyList xs -> PyList (map simpExpr xs)
  PyTuple xs -> PyTuple (map simpExpr xs)
  PyDict ps -> PyDict (map (\(Tuple k v) -> Tuple k (simpExpr v)) ps)
  PyDictUpdate b ps -> PyDictUpdate (simpExpr b) (map (\(Tuple k v) -> Tuple k (simpExpr v)) ps)
  PyAttr e f -> PyAttr (simpExpr e) f
  PyIndex a i -> PyIndex (simpExpr a) (simpExpr i)
  PyCall f xs -> PyCall (simpExpr f) (map simpExpr xs)
  PyRuntimeCall h xs -> PyRuntimeCall h (map simpExpr xs)
  PyLambda ps b -> PyLambda ps (simpExpr b)
  PyTypeIs e q -> PyTypeIs (simpExpr e) q
  PyUnary op e -> simpUnary op (simpExpr e)
  PyBinary op a b -> simpBinary op (simpExpr a) (simpExpr b)
  PyTernary c t f -> simpTernary (simpExpr c) (simpExpr t) (simpExpr f)
  other -> other

simpUnary :: PyUnaryOp -> PyExpr -> PyExpr
simpUnary op e = case op, e of
  PyNot, PyBool b -> PyBool (not b)
  PyNot, PyBinary PyEq a b -> PyBinary PyNeq a b
  PyNot, PyBinary PyNeq a b -> PyBinary PyEq a b
  PyNot, PyUnary PyNot inner | isKnownBool inner -> inner
  _, _ -> PyUnary op e

simpBinary :: PyBinaryOp -> PyExpr -> PyExpr -> PyExpr
simpBinary op a b = case op of
  PyEq -> case a, b of
    PyInt x, PyInt y -> PyBool (x == y)
    PyBool x, PyBool y -> PyBool (x == y)
    PyStr x, PyStr y -> PyBool (x == y)
    _, _ -> PyBinary op a b
  PyNeq -> case a, b of
    PyInt x, PyInt y -> PyBool (x /= y)
    PyBool x, PyBool y -> PyBool (x /= y)
    PyStr x, PyStr y -> PyBool (x /= y)
    _, _ -> PyBinary op a b
  PyLt -> case a, b of
    PyInt x, PyInt y -> PyBool (x < y)
    PyBool x, PyBool y -> PyBool (x < y)
    PyStr x, PyStr y -> PyBool (comparePyStr x y == LT)
    _, _ -> PyBinary op a b
  PyLte -> case a, b of
    PyInt x, PyInt y -> PyBool (x <= y)
    PyBool x, PyBool y -> PyBool (x <= y)
    PyStr x, PyStr y -> PyBool (comparePyStr x y /= GT)
    _, _ -> PyBinary op a b
  PyGt -> case a, b of
    PyInt x, PyInt y -> PyBool (x > y)
    PyBool x, PyBool y -> PyBool (x > y)
    PyStr x, PyStr y -> PyBool (comparePyStr x y == GT)
    _, _ -> PyBinary op a b
  PyGte -> case a, b of
    PyInt x, PyInt y -> PyBool (x >= y)
    PyBool x, PyBool y -> PyBool (x >= y)
    PyStr x, PyStr y -> PyBool (comparePyStr x y /= LT)
    _, _ -> PyBinary op a b
  PyOr -> case a, b of
    PyBinary PyLt x1 y1, PyBinary PyEq x2 y2 | eqAtom x1 x2 && eqAtom y1 y2 ->
      PyBinary PyLte x1 y1
    PyBinary PyGt x1 y1, PyBinary PyEq x2 y2 | eqAtom x1 x2 && eqAtom y1 y2 ->
      PyBinary PyGte x1 y1
    PyBool false, rhs -> rhs
    PyBool true, _ -> PyBool true
    _, _ -> PyBinary op a b
  PyAnd -> case a, b of
    PyBool true, rhs -> rhs
    PyBool false, _ -> PyBool false
    _, _ -> PyBinary op a b
  _ -> PyBinary op a b

-- | Compare strings by Unicode code point order to match CPython UCS-4 `<`.
comparePyStr :: String -> String -> Ordering
comparePyStr x y = compare (SCP.toCodePointArray x) (SCP.toCodePointArray y)

simpTernary :: PyExpr -> PyExpr -> PyExpr -> PyExpr
simpTernary c t f = case c, t, f of
  PyBool true, _, _ -> t
  PyBool false, _, _ -> f
  _, PyBool true, PyBool false | isKnownBool c -> c
  _, PyBool false, PyBool true | isKnownBool c -> simpUnary PyNot c
  _, _, _ | eqAtom t f && isPureCond c -> t
  _, _, _ -> PyTernary c t f

isPureCond :: PyExpr -> Boolean
isPureCond = case _ of
  PyVar _ -> true
  PyBool _ -> true
  PyInt _ -> true
  PyUnary PyNot e -> isPureCond e
  _ -> false

isKnownBool :: PyExpr -> Boolean
isKnownBool = case _ of
  PyBool _ -> true
  PyUnary PyNot _ -> true
  PyBinary op _ _ -> case op of
    PyEq -> true
    PyNeq -> true
    PyLt -> true
    PyLte -> true
    PyGt -> true
    PyGte -> true
    PyIs -> true
    PyIsNot -> true
    PyIn -> true
    PyNotIn -> true
    PyAnd -> true
    PyOr -> true
    _ -> false
  _ -> false
