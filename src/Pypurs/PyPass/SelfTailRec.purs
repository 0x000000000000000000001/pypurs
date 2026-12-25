-- | Pure Python AST pass converting direct self-tail-recursive functions
-- | (including `Effect`/`ST` `_e` workers) into `while True:` loops.
module Pypurs.PyPass.SelfTailRec
  ( optimizeModule
  ) where

import Prelude

import Data.Array as Array
import Data.Foldable (any)
import Data.Maybe (Maybe(..))
import Pypurs.PyAst (PyExpr(..), PyIdent, PyModule, PyStmt(..))
import PureScript.Backend.Optimizer.CoreFn (Qualified(..))

optimizeModule :: PyModule -> PyModule
optimizeModule mod = mod { decls = map optStmt mod.decls }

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
    arity = Array.length d.params
  in
    if
      arity > 0 && not (alreadyLoop body0) && not (Array.elem d.name d.params)
        && not (assignsLocal d.name body0)
        && not (hasTopBreakOrContinue body0)
        && hasSelfTailCall d.name arity body0 then
      let
        rewritten = stripTrailingContinue (rewriteTailCalls d.name d.params body0)
      in
        PyDef (d { body = [ PyWhile (PyBool true) rewritten ] })
    else
      PyDef (d { body = body0 })

alreadyLoop :: Array PyStmt -> Boolean
alreadyLoop = case _ of
  [ PyWhile (PyBool true) _ ] -> true
  _ -> false

assignsLocal :: PyIdent -> Array PyStmt -> Boolean
assignsLocal fnName = any check
  where
  check = case _ of
    PyDef inner -> inner.name == fnName
    PyAssign (PyVar (Qualified Nothing id_)) _ -> id_ == fnName
    PyAssign (PyTuple xs) _ -> any isSelf xs
    PyIf _ t f -> assignsLocal fnName t || assignsLocal fnName f
    PyWhile _ b -> assignsLocal fnName b
    PyForRange v _ _ b -> v == fnName || assignsLocal fnName b
    PyForIn v _ b -> v == fnName || assignsLocal fnName b
    _ -> false
  isSelf = case _ of
    PyVar (Qualified Nothing id_) -> id_ == fnName
    _ -> false

hasTopBreakOrContinue :: Array PyStmt -> Boolean
hasTopBreakOrContinue = any check
  where
  check = case _ of
    PyBreak -> true
    PyContinue -> true
    PyIf _ t f -> hasTopBreakOrContinue t || hasTopBreakOrContinue f
    _ -> false

hasSelfTailCall :: PyIdent -> Int -> Array PyStmt -> Boolean
hasSelfTailCall fnName arity = any check
  where
  check = case _ of
    PyReturn (Just (PyCall (PyVar (Qualified Nothing id_)) args)) ->
      id_ == fnName && Array.length args == arity
    PyIf _ t f -> hasSelfTailCall fnName arity t || hasSelfTailCall fnName arity f
    _ -> false

rewriteTailCalls :: PyIdent -> Array PyIdent -> Array PyStmt -> Array PyStmt
rewriteTailCalls fnName params = Array.concatMap step
  where
  arity = Array.length params
  step = case _ of
    PyReturn (Just (PyCall (PyVar (Qualified Nothing id_)) args))
      | id_ == fnName && Array.length args == arity ->
          let
            assignStmt = case params, args of
              [ p0 ], [ a0 ] -> PyAssign (PyVar (Qualified Nothing p0)) a0
              _, _ -> PyAssign (PyTuple (map (PyVar <<< Qualified Nothing) params)) (PyTuple args)
          in
            [ assignStmt, PyContinue ]
    PyIf c t f ->
      [ PyIf c (rewriteTailCalls fnName params t) (rewriteTailCalls fnName params f) ]
    other -> [ other ]

stripTrailingContinue :: Array PyStmt -> Array PyStmt
stripTrailingContinue stmts = case Array.unsnoc stmts of
  Just { init, last: PyContinue } -> init
  _ -> stmts
