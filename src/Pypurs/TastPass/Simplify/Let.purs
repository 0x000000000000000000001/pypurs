-- | Let-binding simplification, value purity, and branch-application
-- | commuting helpers split out of `Pypurs.TastPass.Simplify`.
module Pypurs.TastPass.Simplify.Let
  ( SimplifyEnv
  , LetCallbacks
  , stepLet
  , commuteBranchApp
  , isPureVal
  , replaceWithFreshM
  ) where

import Prelude

import Control.Monad.State (State)
import Data.Array as A
import Data.Array.NonEmpty as NEA
import Data.Map (Map)
import Data.Map as Map
import Data.Maybe (Maybe(..))
import Data.Traversable (traverse)
import Data.Tuple (Tuple(..))
import Pypurs.Budget as Budget
import Pypurs.Foreign.PureFfi (PureFfiMap)
import Pypurs.TastPass.Common.Freshen (freshLevel, freshenBindersM)
import Pypurs.TastPass.Common.NeutralExpr (Binder, bounded, local, peel)
import Pypurs.TastPass.Common.Scope
  ( countLevelCap
  , exprSizeCap
  , freeLevels
  , hasFreeLevel
  , renameLevelWithIdent
  , replaceLevelWithExpr
  , traverseNonShadowed
  )
import Pypurs.TastPass.Simplify.Predicates
  ( allUsesAreCalls
  , bodyInspects
  , capturesAny
  , isAtomicSub
  , isCheapAtom
  , isCoreUnaryCtor
  , isPurePartialApp
  , onlyProjectedOrTagChecked
  )
import Pypurs.TastPass.Simplify.Rules as Rules
import Pypurs.TastPass.StaticSpec.Support (hasEffects, hasLetRec)
import PureScript.Backend.Optimizer.CoreFn (Ident, Literal(..), Prop(..), Qualified)
import PureScript.Backend.Optimizer.Semantics (NeutralExpr(..))
import PureScript.Backend.Optimizer.Syntax
  ( BackendOperator(..)
  , BackendSyntax(..)
  , Level
  , Pair(..)
  )

type SimplifyEnv =
  { pureFfi :: PureFfiMap
  , pureArities :: Map (Qualified Ident) Int
  }

type LetCallbacks =
  { simplifyExpr :: SimplifyEnv -> Int -> NeutralExpr -> State Int NeutralExpr
  , step :: SimplifyEnv -> Int -> NeutralExpr -> State Int NeutralExpr
  , stepBranch ::
      SimplifyEnv
      -> Int
      -> NeutralExpr
      -> NEA.NonEmptyArray (Pair NeutralExpr)
      -> NeutralExpr
      -> State Int NeutralExpr
  , stepWrapLets ::
      SimplifyEnv -> Int -> Array (Tuple Binder NeutralExpr) -> NeutralExpr -> State Int NeutralExpr
  }

commuteBranchApp
  :: LetCallbacks
  -> SimplifyEnv
  -> Int
  -> NeutralExpr
  -> NEA.NonEmptyArray (Pair NeutralExpr)
  -> NeutralExpr
  -> NEA.NonEmptyArray NeutralExpr
  -> State Int NeutralExpr
commuteBranchApp cb env fuel expr pairs def args = do
  let
    bindArg a =
      if isCheapAtom a then pure { bind: Nothing, ref: a }
      else do
        l <- freshLevel
        pure { bind: Just (Tuple (Tuple Nothing l) a), ref: NeutralExpr (Local Nothing l) }
  prepared <- traverse bindArg (NEA.toArray args)
  let binds = A.mapMaybe _.bind prepared
  let argRefs = map _.ref prepared
  case NEA.fromArray argRefs of
    Nothing -> pure expr
    Just neRefs -> do
      pairs' <- traverse
        (\(Pair c b) -> Pair c <$> cb.step env (fuel - 1) (NeutralExpr (App b neRefs)))
        pairs
      def' <- cb.step env (fuel - 1) (NeutralExpr (App def neRefs))
      br <- cb.stepBranch env (fuel - 1) (NeutralExpr (Branch pairs' def')) pairs' def'
      cb.stepWrapLets env (fuel - 1) binds br

stepLet
  :: LetCallbacks
  -> SimplifyEnv
  -> Int
  -> Maybe Ident
  -> Level
  -> NeutralExpr
  -> NeutralExpr
  -> State Int NeutralExpr
stepLet cb env fuel ident lvl val body
  | fuel <= 0 = pure (NeutralExpr (Let ident lvl val body))
  | local lvl body = pure val
  | not (hasFreeLevel lvl body) && isPureVal env val = pure body
  | isAtomicSub val body = do
      let subbed = replaceLevelWithExpr lvl val body
      cb.simplifyExpr env (fuel - 1) subbed
  | (Rules.isPartialTraverseArray val || isPurePartialApp (isPureVal env) env.pureArities val)
      && countLevelCap 2 lvl body == 1
      && allUsesAreCalls lvl (freeLevels val) body = do
      subbed <- replaceWithFreshM lvl val body
      cb.simplifyExpr env (fuel - 1) subbed
  | otherwise = case peel val of
      Let id2 l2 v1 v2 -> do
        Tuple l2' v2' <-
          if l2 == lvl || hasFreeLevel l2 body then do
            fresh <- freshLevel
            pure (Tuple fresh (renameLevelWithIdent l2 id2 fresh v2))
          else pure (Tuple l2 v2)
        inner <- stepLet cb env (fuel - 1) ident lvl v2' body
        stepLet cb env (fuel - 1) id2 l2' v1 inner
      Lit (LitRecord _) -> tryInlineProjected cb env fuel ident lvl val body
      CtorSaturated _ _ _ _ _ -> tryInlineProjected cb env fuel ident lvl val body
      App fn args | Var q <- peel fn, isCoreUnaryCtor q, [ _ ] <- NEA.toArray args ->
        tryInlineProjected cb env fuel ident lvl val body
      Abs _ _ -> tryInlineLambda cb env fuel ident lvl val body
      UncurriedAbs _ _ -> tryInlineLambda cb env fuel ident lvl val body
      Branch pairs def
        | countLevelCap 2 lvl body == 1 && allUsesAreCalls lvl (freeLevels val) body
            && not (capturesAny lvl (freeLevels val) body)
            && not (hasEffects val)
            && not (hasLetRec val) ->
            replaceWithFreshM lvl val body >>= cb.simplifyExpr env (fuel - 1)
        | NEA.length pairs <= Budget.caseOfCaseMaxArms
        , Rules.caseOfCaseFits pairs def body
        , bodyInspects lvl body -> do
            let
              commuteArm b = do
                bodyFresh <- freshenBindersM body
                stepLet cb env (fuel - 1) ident lvl b bodyFresh
            pairs' <- traverse (\(Pair c b) -> Pair c <$> commuteArm b) pairs
            def' <- commuteArm def
            cb.stepBranch env (fuel - 1) (NeutralExpr (Branch pairs' def')) pairs' def'
      _ -> pure (NeutralExpr (Let ident lvl val body))

tryInlineProjected
  :: LetCallbacks
  -> SimplifyEnv
  -> Int
  -> Maybe Ident
  -> Level
  -> NeutralExpr
  -> NeutralExpr
  -> State Int NeutralExpr
tryInlineProjected cb env fuel ident lvl val body =
  let
    fvs = freeLevels val
  in
    if
      isPureVal env val
        && bounded Budget.inlineBody val
        && onlyProjectedOrTagChecked lvl fvs body then do
      subbed <- replaceWithFreshM lvl val body
      cb.simplifyExpr env (fuel - 1) subbed
    else
      pure (NeutralExpr (Let ident lvl val body))

tryInlineLambda
  :: LetCallbacks
  -> SimplifyEnv
  -> Int
  -> Maybe Ident
  -> Level
  -> NeutralExpr
  -> NeutralExpr
  -> State Int NeutralExpr
tryInlineLambda cb env fuel ident lvl val body =
  let
    uses = countLevelCap (Budget.smallInlineMaxUses + 1) lvl body
    fvs = freeLevels val
    canInline =
      bounded Budget.inlineBody val
        &&
          ( (uses == 1 && not (capturesAny lvl fvs body))
              ||
                ( not (hasLetRec val) && uses <= Budget.smallInlineMaxUses
                    && exprSizeCap Budget.smallInlineMaxNodes val < Budget.smallInlineMaxNodes
                    && allUsesAreCalls lvl fvs body
                )
          )
  in
    if canInline then do
      subbed <- replaceWithFreshM lvl val body
      cb.simplifyExpr env (fuel - 1) subbed
    else
      pure (NeutralExpr (Let ident lvl val body))

replaceWithFreshM :: Level -> NeutralExpr -> NeutralExpr -> State Int NeutralExpr
replaceWithFreshM target replacement = go
  where
  go (NeutralExpr syntax) = case syntax of
    Local _ l | l == target -> freshenBindersM replacement
    other -> traverseNonShadowed target go other

isPureVal :: SimplifyEnv -> NeutralExpr -> Boolean
isPureVal env = go
  where
  go (NeutralExpr syntax) = case syntax of
    Var _ -> true
    Local _ _ -> true
    CtorDef _ _ _ _ -> true
    PrimUndefined -> true
    Lit (LitArray xs) -> A.all go xs
    Lit (LitRecord ps) -> A.all (\(Prop _ v) -> go v) ps
    Lit _ -> true
    Abs _ _ -> true
    UncurriedAbs _ _ -> true
    Typed _ e -> go e
    TypeApp e _ -> go e
    Accessor e _ -> go e
    Update e ps -> go e && A.all (\(Prop _ v) -> go v) ps
    CtorSaturated _ _ _ _ fs -> A.all (\(Tuple _ v) -> go v) fs
    PrimOp (Op1 _ a) -> go a
    PrimOp (Op2 _ a b) -> go a && go b
    App fn args
      | Var q <- peel fn
      , Just arity <- Map.lookup q env.pureArities
      , NEA.length args < arity ->
          NEA.all go args
    _ -> false
