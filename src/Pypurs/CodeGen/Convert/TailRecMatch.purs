-- | Structural recognizer for inlined `Effect` and `ST` `tailRecM` loops
-- | (`untilE` / `ST.while` with a `Ref` holding `Step`), covering both shared
-- | step-function calls and PBO beta-reduced step bodies.
module Pypurs.CodeGen.Convert.TailRecMatch
  ( DoneCont(..)
  , OneArgAbs
  , TailRecMatch
  , InlinedTailRecMatch
  , matchOneArgAbs
  , matchTailRecCore
  , matchInlinedTailRecCore
  , module SupportReExport
  ) where

import Prelude

import Data.Array.NonEmpty as NEA
import Data.Maybe (Maybe(..), maybe)
import Data.Tuple (Tuple(..))
import Pypurs.CodeGen.Convert.TailRecMatch.Support
  ( countTcoLevel
  , flattenAnyCall
  , isBoolLit
  , isCtorField0
  , isCtorTag
  , isFailTco
  , isLocalTco
  , isQualified
  , matchSingleArgCall
  , onlyLoopField0
  , peelLocalAlias
  , peelTco
  , replaceLoopField0
  , sameStepFn
  , unwrapDefer
  )
import Pypurs.CodeGen.Convert.TailRecMatch.Support (countTcoLevel, isCtor1, peelTco) as SupportReExport
import PureScript.Backend.Optimizer.Codegen.Tco (TcoExpr)
import PureScript.Backend.Optimizer.CoreFn (Ident(..))
import PureScript.Backend.Optimizer.Syntax (BackendEffect(..), BackendSyntax(..), Level, Pair(..))

data DoneCont
  = DoneEnd
  | DoneLet (Maybe Ident) Level TcoExpr
  | DoneRaw (Maybe Ident) Level TcoExpr

type OneArgAbs =
  { pId :: Maybe Ident
  , pLvl :: Level
  , body :: TcoExpr
  }

type TailRecMatch =
  { stepFn :: TcoExpr
  , initArg :: TcoExpr
  , doneCont :: DoneCont
  }

type InlinedTailRecMatch =
  { initStep :: TcoExpr
  , param :: Maybe { id :: Maybe Ident, lvl :: Level }
  , loopStep :: TcoExpr
  , doneCont :: DoneCont
  }

type RefTailRecSkeleton =
  { rLvl :: Level
  , mbReadLvl :: Maybe Level
  , initExpr :: TcoExpr
  , loopCurLvl :: Level
  , loopRawStep :: TcoExpr
  , doneCont :: DoneCont
  }

matchOneArgAbs :: TcoExpr -> Maybe OneArgAbs
matchOneArgAbs expr = case peelTco expr of
  Abs params body -> case NEA.toArray params of
    [ Tuple pId pLvl ] -> Just { pId, pLvl, body }
    _ -> Nothing
  UncurriedAbs [ Tuple pId pLvl ] body -> Just { pId, pLvl, body }
  _ -> Nothing

matchTailRecCore :: Maybe Level -> TcoExpr -> Maybe TailRecMatch
matchTailRecCore mbStepLvl expr = do
  sk <- matchRefTailRecSkeleton expr
  Tuple stepFn1 initArg <- matchSingleArgCall sk.initExpr
  case mbStepLvl of
    Just expectedLvl | not (isLocalTco expectedLvl stepFn1) -> Nothing
    _ -> pure unit
  Tuple stepFn2 loopArg <- matchSingleArgCall sk.loopRawStep
  if
    sameStepFn stepFn1 stepFn2 && isCtorField0 "Control.Monad.Rec.Class" "Loop" sk.loopCurLvl
      loopArg then
    Just { stepFn: stepFn1, initArg, doneCont: sk.doneCont }
  else Nothing

matchInlinedTailRecCore :: TcoExpr -> Maybe InlinedTailRecMatch
matchInlinedTailRecCore expr = do
  sk <- matchRefTailRecSkeleton expr
  { param, loopStep } <- extractInlinedStep sk.rLvl sk.mbReadLvl sk.loopCurLvl sk.loopRawStep
  Just { initStep: sk.initExpr, param, loopStep, doneCont: sk.doneCont }

matchRefTailRecSkeleton :: TcoExpr -> Maybe RefTailRecSkeleton
matchRefTailRecSkeleton expr = case peelTco expr of
  Let _ tmpLvl initExpr body -> case matchRefBindLeft (Just tmpLvl) initExpr body of
    Just sk -> Just sk
    Nothing -> matchRefBindRight expr
  _ -> case matchRefBindLeft Nothing expr expr of
    Just sk -> Just sk
    Nothing -> matchRefBindRight expr

matchRefBindLeft :: Maybe Level -> TcoExpr -> TcoExpr -> Maybe RefTailRecSkeleton
matchRefBindLeft mbTmpLvl initOverride expr = case peelTco expr of
  EffectBind _ rLvl lhs afterNew -> case peelTco (unwrapDefer lhs) of
    EffectBind _ v0Lvl innerInit refNewExpr -> case peelTco refNewExpr of
      PrimEffect (EffectRefNew v0Ref) | isLocalTco v0Lvl v0Ref ->
        case mbTmpLvl of
          Just tmpLvl ->
            if isLocalTco tmpLvl innerInit && countTcoLevel tmpLvl afterNew == 0 then
              matchAfterRef rLvl initOverride afterNew
            else Nothing
          Nothing -> matchAfterRef rLvl innerInit afterNew
      _ -> Nothing
    _ -> Nothing
  _ -> Nothing

matchRefBindRight :: TcoExpr -> Maybe RefTailRecSkeleton
matchRefBindRight expr = case peelBindWithOptionalLet expr of
  Just { bindLvl: v0Lvl, effExpr: initExpr, rest: afterInit } ->
    case peelTco afterInit of
      EffectBind _ rLvl refNewExpr afterNew -> do
        case peelTco refNewExpr of
          PrimEffect (EffectRefNew v0Ref) | isLocalTco v0Lvl v0Ref -> pure unit
          _ -> Nothing
        if countTcoLevel v0Lvl afterNew /= 0 then Nothing else pure unit
        matchAfterRef rLvl initExpr afterNew
      _ -> Nothing
  Nothing -> Nothing

peelBindWithOptionalLet
  :: TcoExpr -> Maybe { bindLvl :: Level, effExpr :: TcoExpr, rest :: TcoExpr }
peelBindWithOptionalLet expr = case peelTco expr of
  EffectBind _ lvl effExpr rest -> Just { bindLvl: lvl, effExpr, rest }
  Let _ tmpLvl effExpr body -> case peelTco body of
    EffectBind _ lvl refExpr rest
      | isLocalTco tmpLvl refExpr && countTcoLevel tmpLvl rest == 0 ->
          Just { bindLvl: lvl, effExpr, rest }
    _ -> Nothing
  _ -> Nothing

isDirectRefRead :: Level -> TcoExpr -> Boolean
isDirectRefRead rLvl expr = case peelTco expr of
  PrimEffect (EffectRefRead rRef) -> isLocalTco rLvl rRef
  _ -> false

isRefRead :: Level -> Maybe Level -> TcoExpr -> Boolean
isRefRead rLvl mbReadLvl expr =
  isDirectRefRead rLvl expr || maybe false (\rl -> isLocalTco rl expr) mbReadLvl

matchAfterRef :: Level -> TcoExpr -> TcoExpr -> Maybe RefTailRecSkeleton
matchAfterRef rLvl initExpr afterNew = case peelTco afterNew of
  Let _ readLvl refReadExpr rest | isDirectRefRead rLvl refReadExpr ->
    matchAfterRefBody rLvl (Just readLvl) initExpr rest
  _ -> matchAfterRefBody rLvl Nothing initExpr afterNew

matchAfterRefBody :: Level -> Maybe Level -> TcoExpr -> TcoExpr -> Maybe RefTailRecSkeleton
matchAfterRefBody rLvl mbReadLvl initExpr afterNew = case peelTco afterNew of
  EffectBind _ _ loopCall afterLoop -> case peelTco afterLoop of
    EffectBind finalId finalLvl refReadExpr cont -> do
      if not (isRefRead rLvl mbReadLvl refReadExpr) then Nothing else pure unit
      if countTcoLevel rLvl cont /= 0 then Nothing else pure unit
      if maybe false (\rl -> countTcoLevel rl cont /= 0) mbReadLvl then Nothing else pure unit
      { loopCurLvl, loopRawStep } <- matchLoopCall rLvl mbReadLvl loopCall
      Just
        { rLvl
        , mbReadLvl
        , initExpr
        , loopCurLvl
        , loopRawStep
        , doneCont: classifyDoneCont finalId finalLvl cont
        }
    _ -> Nothing
  _ -> Nothing

matchLoopCall
  :: Level -> Maybe Level -> TcoExpr -> Maybe { loopCurLvl :: Level, loopRawStep :: TcoExpr }
matchLoopCall rLvl mbReadLvl loopCall = case flattenAnyCall (unwrapDefer loopCall) of
  Tuple head [ body ] | isQualified "Effect" "untilE" head ->
    matchLoopBody rLvl mbReadLvl true (unwrapDefer body)
  Tuple head [ condBody, loopBody ]
    | isQualified "Control.Monad.ST.Internal" "while" head ->
        if matchStWhileCond rLvl mbReadLvl (unwrapDefer condBody) then
          matchLoopBody rLvl mbReadLvl false (unwrapDefer loopBody)
        else Nothing
  _ -> Nothing

matchStWhileCond :: Level -> Maybe Level -> TcoExpr -> Boolean
matchStWhileCond rLvl mbReadLvl condBody = case peelTco condBody of
  EffectBind _ sLvl refReadExpr rest | isRefRead rLvl mbReadLvl refReadExpr ->
    let
      Tuple targetLvl inner = peelLocalAlias sLvl rest
    in
      case peelTco inner of
        EffectPure checkExpr ->
          let
            Tuple targetLvl2 checkInner = peelLocalAlias targetLvl checkExpr
          in
            isCtorTag "Control.Monad.Rec.Class" "Loop" targetLvl2 checkInner
        _ -> false
  _ -> false

matchLoopBody
  :: Level
  -> Maybe Level
  -> Boolean
  -> TcoExpr
  -> Maybe { loopCurLvl :: Level, loopRawStep :: TcoExpr }
matchLoopBody rLvl mbReadLvl isUntil body = case peelTco body of
  EffectBind _ curLvl refReadExpr branchExpr | isRefRead rLvl mbReadLvl refReadExpr ->
    matchStepBranch rLvl curLvl isUntil branchExpr
  _ -> Nothing

matchStepBranch
  :: Level -> Level -> Boolean -> TcoExpr -> Maybe { loopCurLvl :: Level, loopRawStep :: TcoExpr }
matchStepBranch rLvl curLvl isUntil branchExpr =
  let
    Tuple targetLvl inner = peelLocalAlias curLvl branchExpr
  in
    case peelTco inner of
      Branch pairs def | isFailTco def -> case NEA.toArray pairs of
        [ Pair c1 b1, Pair c2 b2 ]
          | isCtorTag "Control.Monad.Rec.Class" "Loop" targetLvl c1
          , isCtorTag "Control.Monad.Rec.Class" "Done" targetLvl c2
          , matchDoneArm isUntil b2 -> do
              loopRawStep <- matchLoopArmWrite rLvl isUntil b1
              Just { loopCurLvl: targetLvl, loopRawStep }
        _ -> Nothing
      _ -> Nothing

matchLoopArmWrite :: Level -> Boolean -> TcoExpr -> Maybe TcoExpr
matchLoopArmWrite rLvl isUntil arm = case peelBindWithOptionalLet arm of
  Just { bindLvl: eLvl, effExpr: rawStep, rest: afterCall } ->
    case peelTco (unwrapDefer afterCall) of
      PrimEffect (EffectRefWrite rRef eRef)
        | not isUntil && isLocalTco rLvl rRef && isLocalTco eLvl eRef -> Just rawStep
      EffectBind _ _ writeExpr retExpr -> case peelTco (unwrapDefer writeExpr) of
        PrimEffect (EffectRefWrite rRef eRef)
          | isLocalTco rLvl rRef && isLocalTco eLvl eRef ->
              case peelTco (unwrapDefer retExpr) of
                EffectPure retVal | not isUntil || isBoolLit false retVal -> Just rawStep
                _ -> Nothing
        _ -> Nothing
      _ -> Nothing
  Nothing -> Nothing

matchDoneArm :: Boolean -> TcoExpr -> Boolean
matchDoneArm isUntil arm = case peelTco (unwrapDefer arm) of
  EffectPure retVal -> not isUntil || isBoolLit true retVal
  _ -> false

classifyDoneCont :: Maybe Ident -> Level -> TcoExpr -> DoneCont
classifyDoneCont finalId finalLvl cont = case peelTco cont of
  EffectPure inner | isExtractDone finalLvl inner -> DoneEnd
  Let bindId bindLvl val rest
    | isExtractDone finalLvl val && countTcoLevel finalLvl rest == 0 ->
        DoneLet bindId bindLvl rest
  _ -> DoneRaw finalId finalLvl cont

isExtractDone :: Level -> TcoExpr -> Boolean
isExtractDone finalLvl expr =
  let
    Tuple targetLvl inner = peelLocalAlias finalLvl expr
  in
    case peelTco inner of
      Branch pairs def | isFailTco def -> case NEA.toArray pairs of
        [ Pair cond body ] ->
          isCtorTag "Control.Monad.Rec.Class" "Done" targetLvl cond
            && isCtorField0 "Control.Monad.Rec.Class" "Done" targetLvl body
        _ -> false
      _ -> false

extractInlinedStep
  :: Level
  -> Maybe Level
  -> Level
  -> TcoExpr
  -> Maybe { param :: Maybe { id :: Maybe Ident, lvl :: Level }, loopStep :: TcoExpr }
extractInlinedStep rLvl mbReadLvl curLvl rawStep =
  let
    unwrapped = unwrapDefer rawStep
    readFree e = maybe true (\rl -> countTcoLevel rl e == 0) mbReadLvl
  in
    case peelTco unwrapped of
      Let pId pLvl val body
        | isCtorField0 "Control.Monad.Rec.Class" "Loop" curLvl val
        , countTcoLevel curLvl body == 0
        , countTcoLevel rLvl body == 0
        , readFree body ->
            Just { param: Just { id: pId, lvl: pLvl }, loopStep: body }
      _
        | countTcoLevel curLvl unwrapped == 0
        , countTcoLevel rLvl unwrapped == 0
        , readFree unwrapped ->
            Just { param: Nothing, loopStep: unwrapped }
        | countTcoLevel rLvl unwrapped == 0
        , readFree unwrapped
        , onlyLoopField0 curLvl unwrapped ->
            Just
              { param: Just { id: Just (Ident "state"), lvl: curLvl }
              , loopStep: replaceLoopField0 curLvl unwrapped
              }
      _ -> Nothing
