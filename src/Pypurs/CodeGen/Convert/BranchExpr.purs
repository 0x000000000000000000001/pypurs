-- | Expression-position `Branch` lowering (pure inline Python ternary chains
-- | with statement-level `if`/`else` fallback when any arm emits statements).
module Pypurs.CodeGen.Convert.BranchExpr
  ( codegenBranchExpr
  ) where

import Prelude

import Data.Array as Array
import Data.Maybe (Maybe(..))
import Data.Tuple (Tuple(..))
import Pypurs.CodeGen.Convert.Block (Lowered)
import Pypurs.CodeGen.Convert.Env (CodegenEnv, genFresh, localVar)
import Pypurs.PyAst (PyExpr(..), PyIdent, PyStmt(..))
import PureScript.Backend.Optimizer.Codegen.Tco (TcoExpr)
import PureScript.Backend.Optimizer.Syntax (Pair(..))

codegenBranchExpr
  :: (CodegenEnv -> TcoExpr -> Lowered)
  -> CodegenEnv
  -> Array (Pair TcoExpr)
  -> TcoExpr
  -> Lowered
codegenBranchExpr lower env branches fallback = case tryPureTernary lower env branches fallback of
  Just res -> res
  Nothing ->
    let
      Tuple resVar env0 = genFresh "br" env
      res = emitBranchChain lower env0 resVar branches fallback
    in
      { stmts: res.stmts, expr: localVar resVar, env: res.env }

tryPureTernary
  :: (CodegenEnv -> TcoExpr -> Lowered)
  -> CodegenEnv
  -> Array (Pair TcoExpr)
  -> TcoExpr
  -> Maybe Lowered
tryPureTernary lower env0 branches fallback = case Array.uncons branches of
  Nothing ->
    let
      rf = lower env0 fallback
    in
      if Array.null rf.stmts then Just rf else Nothing
  Just { head: Pair c0 b0, tail } ->
    let
      rc0 = lower env0 c0
      rb0 = lower rc0.env b0
    in
      if not (Array.null rb0.stmts) then Nothing
      else map
        (\rt -> { stmts: rc0.stmts, expr: PyTernary rc0.expr rb0.expr rt.expr, env: rt.env })
        (goPure rb0.env tail fallback)
  where
  goPure env bs fb = case Array.uncons bs of
    Nothing ->
      let
        rf = lower env fb
      in
        if Array.null rf.stmts then Just rf else Nothing
    Just { head: Pair c b, tail } ->
      let
        rc = lower env c
        rb = lower rc.env b
      in
        if not (Array.null rc.stmts) || not (Array.null rb.stmts) then Nothing
        else map
          (\rt -> { stmts: [], expr: PyTernary rc.expr rb.expr rt.expr, env: rt.env })
          (goPure rb.env tail fb)

emitBranchChain
  :: (CodegenEnv -> TcoExpr -> Lowered)
  -> CodegenEnv
  -> PyIdent
  -> Array (Pair TcoExpr)
  -> TcoExpr
  -> { stmts :: Array PyStmt, env :: CodegenEnv }
emitBranchChain lower env target branches fallback = case Array.uncons branches of
  Nothing ->
    let
      rf = lower env fallback
    in
      { stmts: rf.stmts <> [ PyAssign (localVar target) rf.expr ], env: rf.env }
  Just { head: Pair c b, tail } ->
    let
      rc = lower env c
      rb = lower rc.env b
      rt = emitBranchChain lower rb.env target tail fallback
      thenStmts = rb.stmts <> [ PyAssign (localVar target) rb.expr ]
    in
      { stmts: rc.stmts <> [ PyIf rc.expr thenStmts rt.stmts ], env: rt.env }
