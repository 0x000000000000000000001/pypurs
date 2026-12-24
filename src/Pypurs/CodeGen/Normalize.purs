-- | Normalize a TAST `NeutralExpr` before TCO analysis and Python codegen:
-- | erase `Typed` / `TypeApp` wrappers, flatten nested `Abs` and `App` spines,
-- | and expose tail-position boolean short-circuiting (`&&` / `||`) as `Branch`
-- | inside recursive functions so `Tco.analyze` lowers `eq`/`all`/`any` to loops.
module Pypurs.CodeGen.Normalize
  ( normalizeExpr
  , normalizeGroup
  ) where

import Prelude

import Data.Array.NonEmpty as NonEmptyArray
import Data.Tuple (Tuple(..))
import PureScript.Backend.Optimizer.Convert (BackendBindingGroup)
import PureScript.Backend.Optimizer.CoreFn (Ident, Literal(..))
import PureScript.Backend.Optimizer.Semantics (NeutralExpr(..))
import PureScript.Backend.Optimizer.Syntax
  ( BackendOperator(..)
  , BackendOperator2(..)
  , BackendSyntax(..)
  , Pair(..)
  )

normalizeGroup
  :: BackendBindingGroup Ident NeutralExpr
  -> BackendBindingGroup Ident NeutralExpr
normalizeGroup grp =
  grp
    { bindings = map
        ( \(Tuple id_ expr) ->
            let
              e1 = normalizeExpr expr
            in
              Tuple id_ (if grp.recursive then expandRecTail e1 else e1)
        )
        grp.bindings
    }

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
  LetRec lvl bs body ->
    NeutralExpr
      ( LetRec lvl
          (map (\(Tuple id_ b) -> Tuple id_ (expandRecTail (normalizeExpr b))) bs)
          (normalizeExpr body)
      )
  _ -> NeutralExpr (map normalizeExpr expr)

expandRecTail :: NeutralExpr -> NeutralExpr
expandRecTail = case _ of
  NeutralExpr (Abs args body) -> NeutralExpr (Abs args (expandTailBool body))
  other -> other

expandTailBool :: NeutralExpr -> NeutralExpr
expandTailBool ne@(NeutralExpr expr) = case expr of
  PrimOp (Op2 OpBooleanAnd a b) ->
    NeutralExpr
      ( Branch (NonEmptyArray.singleton (Pair a (expandTailBool b)))
          (NeutralExpr (Lit (LitBoolean false)))
      )
  PrimOp (Op2 OpBooleanOr a b) ->
    NeutralExpr
      ( Branch (NonEmptyArray.singleton (Pair a (NeutralExpr (Lit (LitBoolean true)))))
          (expandTailBool b)
      )
  Branch branches fb ->
    NeutralExpr
      ( Branch (map (\(Pair c b) -> Pair c (expandTailBool b)) branches)
          (expandTailBool fb)
      )
  Let id_ lvl b body ->
    NeutralExpr (Let id_ lvl b (expandTailBool body))
  LetRec lvl bs body ->
    NeutralExpr (LetRec lvl bs (expandTailBool body))
  _ -> ne
