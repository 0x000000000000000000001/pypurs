-- | Allocation-free Python `while True:` lowering for `Effect` and `ST` `tailRecM`
-- | loops (direct calls and PBO-inlined `Ref`/`while`/`untilE` skeletons).
module Pypurs.CodeGen.Convert.TailRec
  ( TailRecCallbacks
  , tryEmitTailRecLet
  , tryEmitTailRecBind
  , tryEmitDirectTailRec
  ) where

import Prelude

import Data.Array as Array
import Data.Array.NonEmpty as NEA
import Data.Map as Map
import Data.Maybe (Maybe(..), isNothing)
import Data.Tuple (Tuple(..))
import Pypurs.CodeGen.Convert.Env
  ( BlockMode
  , CodegenEnv(..)
  , CodegenRefType(..)
  , ReturnMode(..)
  , freshName
  , genFresh
  , localVar
  )
import Pypurs.CodeGen.Convert.Local (BlockCallbacks, emitEffectStep, ensureNonEmpty)
import Pypurs.CodeGen.Convert.TailRecMatch
  ( DoneCont(..)
  , InlinedTailRecMatch
  , OneArgAbs
  , countTcoLevel
  , isCtor1
  , matchInlinedTailRecCore
  , matchOneArgAbs
  , matchTailRecCore
  , peelTco
  )
import Pypurs.CodeGen.Intrinsics.String (bindIfComplex)
import Pypurs.PyAst (PyBinaryOp(..), PyExpr(..), PyIdent(..), PyStmt(..), PyUnaryOp(..))
import Pypurs.RuntimeNames as RN
import PureScript.Backend.Optimizer.Codegen.Tco (TcoExpr(..))
import PureScript.Backend.Optimizer.CoreFn (Ident(..), ModuleName(..), Qualified(..))
import PureScript.Backend.Optimizer.Syntax (BackendSyntax(..), Level, Pair(..))

type TailRecCallbacks =
  { block :: BlockCallbacks
  , emitBlock :: BlockCallbacks -> BlockMode -> CodegenEnv -> TcoExpr -> Array PyStmt
  }

type StepTarget =
  { isInit :: Boolean
  , paramId :: PyIdent
  , resId :: PyIdent
  , doneFlagId :: Maybe PyIdent
  , directReturn :: Boolean
  }

-- | Lower `let step = \p -> body in <inlined tailRecM core>` directly into a
-- | flat `while True:` loop with zero `Ref`, `Step`, or closure allocations.
tryEmitTailRecLet
  :: TailRecCallbacks
  -> BlockMode
  -> CodegenEnv
  -> Level
  -> TcoExpr
  -> TcoExpr
  -> Maybe (Array PyStmt)
tryEmitTailRecLet cb mode env@(CodegenEnv e) stepLvl stepVal core
  | e.options.devMode || not mode.effect = Nothing
  | otherwise = do
      abs1 <- matchOneArgAbs stepVal
      if countTcoLevel stepLvl core /= 2 then Nothing
      else do
        matched <- matchTailRecCore (Just stepLvl) core
        pure (emitInlineTailRec cb mode env abs1 matched.initArg matched.doneCont)

-- | Lower a PBO-inlined `Effect`/`ST` `tailRecM` skeleton (either calling an
-- | opaque step function or with a beta-reduced step body).
tryEmitTailRecBind
  :: TailRecCallbacks -> BlockMode -> CodegenEnv -> TcoExpr -> Maybe (Array PyStmt)
tryEmitTailRecBind cb mode env@(CodegenEnv e) expr
  | e.options.devMode || not mode.effect = Nothing
  | otherwise = case matchTailRecCore Nothing expr of
      Just matched ->
        Just (emitDynamicTailRec cb mode env matched.stepFn matched.initArg matched.doneCont)
      Nothing -> case matchInlinedTailRecCore expr of
        Just inl -> Just (emitInlinedStepTailRec cb mode env inl)
        Nothing -> Nothing

-- | Lower direct `Control.Monad.Rec.Class.tailRecM dict stepFn initArg` for Effect/ST.
tryEmitDirectTailRec
  :: TailRecCallbacks
  -> BlockMode
  -> CodegenEnv
  -> TcoExpr
  -> Array TcoExpr
  -> Maybe (Array PyStmt)
tryEmitDirectTailRec cb mode env@(CodegenEnv e) fn args
  | e.options.devMode || not mode.effect = Nothing
  | otherwise = case matchDirectEffectTailRec fn args of
      Just { stepFn, initArg } -> case matchOneArgAbs stepFn of
        Just abs1 -> Just (emitInlineTailRec cb mode env abs1 initArg DoneEnd)
        Nothing -> Just (emitDynamicTailRec cb mode env stepFn initArg DoneEnd)
      Nothing -> Nothing

matchDirectEffectTailRec
  :: TcoExpr -> Array TcoExpr -> Maybe { stepFn :: TcoExpr, initArg :: TcoExpr }
matchDirectEffectTailRec fn args = case peelTco fn, args of
  Var (Qualified (Just (ModuleName "Control.Monad.Rec.Class")) (Ident "tailRecM")),
  [ dict, stepFn, initArg ]
    | isEffectMonadRecDict dict -> Just { stepFn, initArg }
  _, _ -> Nothing

isEffectMonadRecDict :: TcoExpr -> Boolean
isEffectMonadRecDict expr = case peelTco expr of
  Var (Qualified (Just (ModuleName "Control.Monad.Rec.Class")) (Ident name)) ->
    name == "monadRecEffect" || name == "monadRecST"
  _ -> false

emitInlineTailRec
  :: TailRecCallbacks
  -> BlockMode
  -> CodegenEnv
  -> OneArgAbs
  -> TcoExpr
  -> DoneCont
  -> Array PyStmt
emitInlineTailRec cb mode env abs1 initArg doneCont =
  let
    rInit = cb.block.lowerExpr env initArg
    Tuple paramIdent env1 = freshName RefStrict abs1.pId abs1.pLvl rInit.env
    Tuple resId env2 = genFresh "trec_res" env1
    paramId = PyUserIdent paramIdent
    directRet = isDirectReturn mode doneCont
    target = { isInit: false, paramId, resId, doneFlagId: Nothing, directReturn: directRet }
    bodyStmts = lowerEffectTailRecStep cb env2 target abs1.body
    loopStmts =
      rInit.stmts
        <>
          [ PyAssign (localVar paramId) rInit.expr
          , PyWhile (PyBool true) (ensureNonEmpty bodyStmts)
          ]
  in
    if directRet then loopStmts
    else finishDoneCont cb mode env2 resId loopStmts doneCont

emitInlinedStepTailRec
  :: TailRecCallbacks -> BlockMode -> CodegenEnv -> InlinedTailRecMatch -> Array PyStmt
emitInlinedStepTailRec cb mode env inl =
  let
    Tuple resId env0 = genFresh "trec_res" env
    Tuple doneFlagId env1 = genFresh "trec_done" env0
    Tuple paramId envLoop = case inl.param of
      Just p ->
        let
          Tuple pid e' = freshName RefStrict p.id p.lvl env1
        in
          Tuple (PyUserIdent pid) e'
      Nothing ->
        let
          Tuple pid e' = genFresh "trec_arg" env1
        in
          Tuple pid e'
    directRet = isDirectReturn mode inl.doneCont
    initTarget =
      { isInit: true
      , paramId
      , resId
      , doneFlagId: if directRet then Nothing else Just doneFlagId
      , directReturn: directRet
      }
    loopTarget =
      { isInit: false, paramId, resId, doneFlagId: Nothing, directReturn: directRet }
    initStmts = lowerEffectTailRecStep cb env1 initTarget inl.initStep
    loopBody = lowerEffectTailRecStep cb envLoop loopTarget inl.loopStep
    whileStmt = PyWhile (PyBool true) (ensureNonEmpty loopBody)
    fullStmts =
      if directRet then
        initStmts <> [ whileStmt ]
      else
        [ PyAssign (localVar doneFlagId) (PyBool false) ]
          <> initStmts
          <> [ PyIf (PyUnary PyNot (localVar doneFlagId)) [ whileStmt ] [] ]
  in
    if directRet then fullStmts
    else finishDoneCont cb mode envLoop resId fullStmts inl.doneCont

emitDynamicTailRec
  :: TailRecCallbacks
  -> BlockMode
  -> CodegenEnv
  -> TcoExpr
  -> TcoExpr
  -> DoneCont
  -> Array PyStmt
emitDynamicTailRec cb mode env stepFn initArg doneCont =
  let
    rFn = cb.block.lowerExpr env stepFn
    Tuple fnv env1 = bindIfComplex "trec_fn" rFn.expr rFn.env
    rInit = cb.block.lowerExpr env1 initArg
    Tuple stepId env2 = genFresh "trec_step" rInit.env
    Tuple resId env3 = genFresh "trec_res" env2
    loopTag = lookupStepTag env3 "Loop" 0
    doneTag = lookupStepTag env3 "Done" 1
    stepVar = localVar stepId
    runStep argExpr = PyCall (PyCall fnv.expr [ argExpr ]) []
    loopStmts =
      rFn.stmts <> fnv.stmts <> rInit.stmts
        <>
          [ PyAssign stepVar (runStep rInit.expr)
          , PyWhile (PyBinary PyEq (PyIndex stepVar (PyInt 0)) (PyInt loopTag))
              [ PyAssign stepVar (runStep (PyIndex stepVar (PyInt 1))) ]
          , PyIf (PyBinary PyNeq (PyIndex stepVar (PyInt 0)) (PyInt doneTag))
              [ PyExprStmt (PyRuntimeCall RN.failHelper []) ]
              []
          , PyAssign (localVar resId) (PyIndex stepVar (PyInt 1))
          ]
  in
    finishDoneCont cb mode env3 resId loopStmts doneCont

lowerEffectTailRecStep :: TailRecCallbacks -> CodegenEnv -> StepTarget -> TcoExpr -> Array PyStmt
lowerEffectTailRecStep cb = go []
  where
  go acc env target expr = case peelTco expr of
    EffectDefer inner -> go acc env target inner
    EffectPure val -> acc <> emitStepValue cb env target val
    EffectBind ident lvl eff body ->
      let
        Tuple effStmts env1 = emitEffectStep cb.emitBlock cb.block env eff ident lvl
      in
        go (acc <> effStmts) env1 target body
    Let ident lvl binding body -> case peelTco body of
      EffectBind outId outLvl (TcoExpr _ (Local refId refLvl)) rest
        | refId == ident && refLvl == lvl && countTcoLevel lvl rest == 0 ->
            let
              Tuple effStmts env1 = emitEffectStep cb.emitBlock cb.block env binding outId outLvl
            in
              go (acc <> effStmts) env1 target rest
      _ ->
        let
          rBind = cb.block.lowerExpr env binding
          Tuple bindId env1 = freshName RefStrict ident lvl rBind.env
          assignStmt = PyAssign (localVar (PyUserIdent bindId)) rBind.expr
        in
          go (acc <> rBind.stmts <> [ assignStmt ]) env1 target body
    Branch branches fallback ->
      acc <> emitStepBranches cb env target (NEA.toArray branches) fallback
    Fail _ ->
      Array.snoc acc (PyExprStmt (PyRuntimeCall RN.failHelper []))
    _ ->
      let
        Tuple tmpId env1 = genFresh "trec_dyn" env
        effStmts = cb.emitBlock cb.block
          { effect: true
          , return: AssignTo tmpId
          , tco: false
          , directTco: false
          , currentLoop: Nothing
          , loopParams: Nothing
          , tcoCatch: Nothing
          , tcoScope: mempty
          , tcoJoins: mempty
          }
          env1
          expr
      in
        acc <> effStmts <> emitDynamicDispatch env1 target (localVar tmpId)

emitStepBranches
  :: TailRecCallbacks
  -> CodegenEnv
  -> StepTarget
  -> Array (Pair TcoExpr)
  -> TcoExpr
  -> Array PyStmt
emitStepBranches cb env target branches fallback = case Array.uncons branches of
  Nothing -> lowerEffectTailRecStep cb env target fallback
  Just { head: Pair condExpr bodyExpr, tail } ->
    let
      rCond = cb.block.lowerExpr env condExpr
      thenStmts = ensureNonEmpty (lowerEffectTailRecStep cb rCond.env target bodyExpr)
      elseStmts = emitStepBranches cb rCond.env target tail fallback
    in
      if not target.isInit && alwaysExits thenStmts then
        rCond.stmts <> [ PyIf rCond.expr thenStmts [] ] <> elseStmts
      else
        rCond.stmts <> [ PyIf rCond.expr thenStmts elseStmts ]

emitStepValue :: TailRecCallbacks -> CodegenEnv -> StepTarget -> TcoExpr -> Array PyStmt
emitStepValue cb env target val
  | Just nextArg <- isCtor1 "Control.Monad.Rec.Class" "Loop" val =
      let
        r = cb.block.lowerExpr env nextArg
        jump = if target.isInit then [] else [ PyContinue ]
      in
        r.stmts <> [ PyAssign (localVar target.paramId) r.expr ] <> jump
  | Just doneVal <- isCtor1 "Control.Monad.Rec.Class" "Done" val =
      let
        r = cb.block.lowerExpr env doneVal
      in
        r.stmts <> emitDoneExit target r.expr
  | otherwise =
      let
        r = cb.block.lowerExpr env val
        Tuple tmpId env1 = genFresh "trec_step" r.env
      in
        r.stmts <> [ PyAssign (localVar tmpId) r.expr ]
          <> emitDynamicDispatch env1 target (localVar tmpId)

emitDoneExit :: StepTarget -> PyExpr -> Array PyStmt
emitDoneExit target valExpr
  | target.directReturn = [ PyReturn (Just valExpr) ]
  | otherwise = case target.doneFlagId of
      Just flagId ->
        [ PyAssign (localVar target.resId) valExpr
        , PyAssign (localVar flagId) (PyBool true)
        ]
      Nothing ->
        [ PyAssign (localVar target.resId) valExpr, PyBreak ]

emitDynamicDispatch :: CodegenEnv -> StepTarget -> PyExpr -> Array PyStmt
emitDynamicDispatch env target stepVar =
  let
    loopTag = lookupStepTag env "Loop" 0
    doneTag = lookupStepTag env "Done" 1
    loopJump = if target.isInit then [] else [ PyContinue ]
    loopArm = [ PyAssign (localVar target.paramId) (PyIndex stepVar (PyInt 1)) ] <> loopJump
    doneArm = emitDoneExit target (PyIndex stepVar (PyInt 1))
    failArm = [ PyExprStmt (PyRuntimeCall RN.failHelper []) ]
  in
    [ PyIf (PyBinary PyEq (PyIndex stepVar (PyInt 0)) (PyInt loopTag)) loopArm
        [ PyIf (PyBinary PyEq (PyIndex stepVar (PyInt 0)) (PyInt doneTag)) doneArm failArm ]
    ]

finishDoneCont
  :: TailRecCallbacks
  -> BlockMode
  -> CodegenEnv
  -> PyIdent
  -> Array PyStmt
  -> DoneCont
  -> Array PyStmt
finishDoneCont cb mode env resId loopStmts = case _ of
  DoneEnd -> emitFinalMode loopStmts mode (localVar resId)
  DoneLet bindId bindLvl rest ->
    let
      Tuple varId env1 = freshName RefStrict bindId bindLvl env
      assign = PyAssign (localVar (PyUserIdent varId)) (localVar resId)
    in
      loopStmts <> [ assign ] <> cb.emitBlock cb.block mode env1 rest
  DoneRaw finalId finalLvl cont ->
    let
      Tuple varId env1 = freshName RefStrict finalId finalLvl env
      doneTag = lookupStepTag env1 "Done" 1
      assign = PyAssign (localVar (PyUserIdent varId)) (PyTuple [ PyInt doneTag, localVar resId ])
    in
      loopStmts <> [ assign ] <> cb.emitBlock cb.block mode env1 cont

emitFinalMode :: Array PyStmt -> BlockMode -> PyExpr -> Array PyStmt
emitFinalMode acc mode expr = case mode.return of
  Return -> Array.snoc acc (PyReturn (Just expr))
  AssignTo target -> Array.snoc acc (PyAssign (localVar target) expr)
  Discard -> Array.snoc acc (PyExprStmt expr)
  Continue -> acc <> [ PyExprStmt expr ]
  UntilBreak -> Array.snoc acc (PyIf expr [ PyBreak ] [])

isDirectReturn :: BlockMode -> DoneCont -> Boolean
isDirectReturn mode = case _ of
  DoneEnd -> mode.return == Return && isNothing mode.tcoCatch
  _ -> false

lookupStepTag :: CodegenEnv -> String -> Int -> Int
lookupStepTag (CodegenEnv e) ctorName defTag =
  case
    Map.lookup (Qualified (Just (ModuleName "Control.Monad.Rec.Class")) (Ident ctorName))
      e.ctorMeta
    of
    Just info -> info.tag
    Nothing -> defTag

alwaysExits :: Array PyStmt -> Boolean
alwaysExits stmts = case Array.last stmts of
  Just (PyReturn _) -> true
  Just PyBreak -> true
  Just PyContinue -> true
  Just (PyRaise _) -> true
  Just (PyIf _ t e) -> not (Array.null e) && alwaysExits t && alwaysExits e
  _ -> false
