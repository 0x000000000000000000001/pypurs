-- | Normalize a TAST `NeutralExpr` before TCO analysis and Python codegen:
-- | erase `Typed` / `TypeApp` wrappers and flatten nested `Abs` and `App` spines
-- | so TCO analysis and uncurried worker dispatch always see true arities.
module Pypurs.CodeGen.Normalize
  ( normalizeExpr
  , normalizeGroup
  ) where

import Prelude

import PureScript.Backend.Optimizer.Convert (BackendBindingGroup)
import PureScript.Backend.Optimizer.CoreFn (Ident)
import PureScript.Backend.Optimizer.Semantics (NeutralExpr(..))
import PureScript.Backend.Optimizer.Syntax (BackendSyntax(..))

normalizeGroup
  :: BackendBindingGroup Ident NeutralExpr
  -> BackendBindingGroup Ident NeutralExpr
normalizeGroup grp =
  grp { bindings = map (map normalizeExpr) grp.bindings }

normalizeExpr :: NeutralExpr -> NeutralExpr
normalizeExpr (NeutralExpr expr) = case expr of
  Typed _ inner -> normalizeExpr inner
  TypeApp inner _ -> normalizeExpr inner
  Abs args1 body -> case normalizeExpr body of
    NeutralExpr (Abs args2 inner) -> NeutralExpr (Abs (args1 <> args2) inner)
    body' -> NeutralExpr (Abs args1 body')
  App fn args1 ->
    let
      fn' = normalizeExpr fn
      args1' = map normalizeExpr args1
    in
      case fn' of
        NeutralExpr (App fn0 args0) -> NeutralExpr (App fn0 (args0 <> args1'))
        _ -> NeutralExpr (App fn' args1')
  _ -> NeutralExpr (map normalizeExpr expr)
