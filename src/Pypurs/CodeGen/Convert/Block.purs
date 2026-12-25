-- | Lower PBO statement blocks, Let/LetRec, Branches, Effects, and native Python loops.
module Pypurs.CodeGen.Convert.Block
  ( module LocalReExport
  , codegenBlockStatements
  ) where

import Prelude

import Data.Array as Array
import Data.Array.NonEmpty as NonEmptyArray
import Data.Foldable (any, foldl, foldr)
import Data.Maybe (Maybe(..))
import Data.Tuple (Tuple(..), uncurry)
import Pypurs.CodeGen.Convert.Env
  ( BlockMode
  , CodegenEnv(..)
  , CodegenRef(..)
  , CodegenRefType(..)
  , FnConv(..)
  , ReturnMode(..)
  , TcoBinding
  , asTcoMutualIdent
  , asUncurriedIdent
  , freshBindingGroup
  , freshName
  , freshNames
  , localVar
  , lookupEffectWorker
  , pureMode
  , pushTcoJoin
  , registerLocalWorker
  , workerIdentFor
  )
import Pypurs.CodeGen.Convert.Local
  ( BlockCallbacks
  , classifyFn
  , emitEffectStep
  , emitLazyLocalBinding
  , emitLocalClassified
  , emitPrimEffectExpr
  , ensureNonEmpty
  , isLazyBinding
  )
import Pypurs.CodeGen.Convert.Local
  ( BlockCallbacks
  , Lowered
  , classifyFn
  , ensureNonEmpty
  , isLazyBinding
  ) as LocalReExport
import Pypurs.CodeGen.Convert.Loops (tryEmitEffectLoop)
import Pypurs.CodeGen.Convert.TailRec
  ( tryEmitDirectTailRec
  , tryEmitTailRecBind
  , tryEmitTailRecLet
  )
import Pypurs.CodeGen.Intrinsics as Intrinsics
import Pypurs.CodeGen.Convert.Tco
  ( codegenTcoJump
  , codegenTcoMutualLoop
  , codegenTcoReturn
  , isTcoJoin
  , mkTcoLoopMode
  , toTcoBindings
  , toTcoJoin
  )
import Pypurs.PyAst (PyExpr(..), PyIdent(..), PyStmt(..))
import PureScript.Backend.Optimizer.Codegen.Tco
  ( TcoAnalysis(..)
  , TcoExpr(..)
  , TcoRef(..)
  )
import PureScript.Backend.Optimizer.Codegen.Tco as Tco
import PureScript.Backend.Optimizer.CoreFn (Ident, ModuleName, Qualified(..))
import PureScript.Backend.Optimizer.Syntax (BackendSyntax(..), Level, Pair(..))

-- | Lower a TcoExpr in statement position (flat Python statements, zero IIFE overhead).
codegenBlockStatements :: BlockCallbacks -> BlockMode -> CodegenEnv -> TcoExpr -> Array PyStmt
codegenBlockStatements cb = go []
  where
  go acc mode env@(CodegenEnv e) tcoExpr@(TcoExpr (TcoAnalysis analysis) expr) = case expr of
    LetRec lvl bindings body ->
      stepLetRec cb go acc mode env e.currentModule analysis.role lvl bindings body
    Let ident lvl binding body ->
      stepLet cb go acc mode env analysis.role ident lvl binding body
    Branch branches fallback ->
      acc <> codegenBranches cb mode env (NonEmptyArray.toArray branches) fallback
    EffectBind ident lvl eff body | mode.effect ->
      case tryEmitTailRecBind { block: cb, emitBlock: codegenBlockStatements } mode env tcoExpr of
        Just tailRecStmts -> acc <> tailRecStmts
        Nothing ->
          let
            Tuple effStmts env1 = emitEffectStep codegenBlockStatements cb env eff ident lvl
          in
            go (acc <> effStmts) mode env1 body
    EffectPure a | mode.effect ->
      emitReturn cb acc mode env a
    EffectDefer a | mode.effect ->
      go acc mode env a
    PrimEffect pe | mode.effect ->
      let
        r = emitPrimEffectExpr cb env pe
      in
        emitFinalExpr (acc <> r.stmts) mode r.expr
    App fn args ->
      stepApp cb go acc mode env e.currentModule tcoExpr fn args
    UncurriedEffectApp fn args | mode.effect ->
      case Intrinsics.tryUncurriedEffectIntrinsic env cb fn args of
        Just r -> emitFinalExpr (acc <> r.stmts) mode r.expr
        Nothing ->
          let
            rFn = cb.lowerExpr env fn
            rArgs = cb.lowerMany rFn.env args
          in
            emitFinalExpr (acc <> rFn.stmts <> rArgs.stmts) mode (PyCall rFn.expr rArgs.exprs)
    Typed _ inner ->
      go acc mode env inner
    _ ->
      emitFallback cb acc mode env tcoExpr

stepApp
  :: BlockCallbacks
  -> (Array PyStmt -> BlockMode -> CodegenEnv -> TcoExpr -> Array PyStmt)
  -> Array PyStmt
  -> BlockMode
  -> CodegenEnv
  -> ModuleName
  -> TcoExpr
  -> TcoExpr
  -> NonEmptyArray.NonEmptyArray TcoExpr
  -> Array PyStmt
stepApp cb _go acc mode env curMod tcoExpr fn args
  | mode.tco
  , Just pop <- matchTcoCall mode curMod fn =
      let
        rArgs = cb.lowerMany env (NonEmptyArray.toArray args)
      in
        acc <> rArgs.stmts <> codegenTcoJump mode.currentLoop mode.loopParams pop rArgs.exprs
  | mode.effect
  , Just loopStmts <-
      tryEmitEffectLoop { lowerExpr: cb.lowerExpr, emitBlock: codegenBlockStatements cb }
        mode
        env
        fn
        (NonEmptyArray.toArray args) =
      acc <> loopStmts
  | mode.effect
  , Just trStmts <-
      tryEmitDirectTailRec { block: cb, emitBlock: codegenBlockStatements }
        mode
        env
        fn
        (NonEmptyArray.toArray args) =
      acc <> trStmts
  | mode.effect
  , Just { worker, arity } <- lookupEffectWorker env fn
  , Array.length (NonEmptyArray.toArray args) == arity =
      let
        rArgs = cb.lowerMany env (NonEmptyArray.toArray args)
      in
        emitFinalExpr (acc <> rArgs.stmts) mode (PyCall worker rArgs.exprs)
  | otherwise = emitFallback cb acc mode env tcoExpr

emitFallback :: BlockCallbacks -> Array PyStmt -> BlockMode -> CodegenEnv -> TcoExpr -> Array PyStmt
emitFallback cb acc mode env tcoExpr =
  if mode.effect then
    let
      r = cb.lowerExpr env tcoExpr
    in
      emitFinalExpr (acc <> r.stmts) mode (PyCall r.expr [])
  else
    emitReturn cb acc mode env tcoExpr

stepLetRec
  :: BlockCallbacks
  -> (Array PyStmt -> BlockMode -> CodegenEnv -> TcoExpr -> Array PyStmt)
  -> Array PyStmt
  -> BlockMode
  -> CodegenEnv
  -> ModuleName
  -> Tco.TcoRole
  -> Level
  -> NonEmptyArray.NonEmptyArray (Tuple Ident TcoExpr)
  -> TcoExpr
  -> Array PyStmt
stepLetRec cb go acc mode env curMod role lvl bindings body =
  case toTcoBindings role bindings of
    Just tco ->
      let
        locals = map (\b -> Tuple (Just b.name) lvl) tco
        tcoRefs = map (uncurry TcoLocal) locals
        { value: tcoNames, accum: env1 } = freshNames RefStrict env locals
        Tuple tcoIdent env2 = case NonEmptyArray.toArray tcoNames of
          [ single ] -> Tuple single env1
          _ -> freshName RefStrict (Just (asTcoMutualIdent (map _.name tco))) lvl env1
        isJoin = isTcoJoin mode.tcoScope role
        baseMode = if isJoin then mode else pureMode
        loopMode = mkTcoLoopMode tcoIdent tcoRefs tco baseMode
        envWorkers = foldl (registerLocalTco lvl) env2
          (NonEmptyArray.toArray (NonEmptyArray.zip tcoNames tco))
        loopStmts = codegenTcoMutualLoop (codegenBlockStatements cb) false loopMode envWorkers
          tcoIdent
          (NonEmptyArray.zip tcoNames tco)
        bodyMode = if isJoin then foldr pushTcoJoin mode locals else mode
      in
        go (acc <> loopStmts) bodyMode envWorkers body
    Nothing -> stepLetRecNonTco cb go acc mode env curMod lvl bindings body

stepLetRecNonTco
  :: BlockCallbacks
  -> (Array PyStmt -> BlockMode -> CodegenEnv -> TcoExpr -> Array PyStmt)
  -> Array PyStmt
  -> BlockMode
  -> CodegenEnv
  -> ModuleName
  -> Level
  -> NonEmptyArray.NonEmptyArray (Tuple Ident TcoExpr)
  -> TcoExpr
  -> Array PyStmt
stepLetRecNonTco cb go acc mode env curMod lvl bindings body =
  let
    group = map (\(Tuple id_ _) -> CodegenLocal (Just id_) lvl) (NonEmptyArray.toArray bindings)
    part = NonEmptyArray.partition (isLazyBinding curMod group) bindings
    resLazy = freshBindingGroup RefLazy lvl env part.no
    resStrict = freshBindingGroup RefStrict lvl resLazy.accum part.yes
    origStrictIds = map (\(Tuple origId _) -> origId) part.yes
    classifiedStrict = Array.zipWith
      ( \origId (Tuple freshId ex) ->
          { origId
          , freshId
          , ex
          , conv: classifyFn resStrict.accum (Just (CodegenLocal (Just origId) lvl)) ex
          }
      )
      origStrictIds
      resStrict.value
    envReg = foldl
      ( \a item -> case item.conv of
          Just conv -> registerLocalWorker (CodegenLocal (Just item.origId) lvl)
            (workerIdentFor item.freshId conv)
            conv
            a
          Nothing -> a
      )
      resStrict.accum
      classifiedStrict
    strictAcc = foldl
      ( \a item ->
          let
            r = emitLocalClassified codegenBlockStatements cb a.env item.freshId item.ex
              item.conv
          in
            { env: r.env, stmts: a.stmts <> r.stmts }
      )
      { env: envReg, stmts: [] }
      classifiedStrict
    lazyStmts = Array.concatMap
      (emitLazyLocalBinding codegenBlockStatements cb strictAcc.env)
      resLazy.value
  in
    go (acc <> strictAcc.stmts <> lazyStmts) mode strictAcc.env body

stepLet
  :: BlockCallbacks
  -> (Array PyStmt -> BlockMode -> CodegenEnv -> TcoExpr -> Array PyStmt)
  -> Array PyStmt
  -> BlockMode
  -> CodegenEnv
  -> Tco.TcoRole
  -> Maybe Ident
  -> Level
  -> TcoExpr
  -> TcoExpr
  -> Array PyStmt
stepLet cb go acc mode env role ident lvl binding body =
  case toTcoJoin mode.tcoScope role binding of
    Just join ->
      let
        Tuple joinId env1 = freshName RefStrict ident lvl env
        resParams = freshNames RefStrict env1 join.arguments
        pyParams = map PyUserIdent resParams.value
        joinMode = mode { currentLoop = Nothing, loopParams = Nothing, tcoCatch = Nothing }
        joinBody = codegenBlockStatements cb joinMode resParams.accum join.body
        joinDef = PyDef
          { name: PyUserIdent joinId, params: pyParams, body: ensureNonEmpty joinBody }
      in
        go (Array.snoc acc joinDef) (pushTcoJoin (Tuple ident lvl) mode) env1 body
    Nothing
      | mode.effect
      , Just trStmts <-
          tryEmitTailRecLet { block: cb, emitBlock: codegenBlockStatements } mode env lvl binding
            body ->
          acc <> trStmts
    Nothing
      | mode.effect
      , Just trStmts <-
          tryEmitTailRecBind { block: cb, emitBlock: codegenBlockStatements } mode env
            (TcoExpr mempty (Let ident lvl binding body)) ->
          acc <> trStmts
    Nothing
      | mode.effect
      , TcoExpr _ (EffectBind outId outLvl (TcoExpr _ (Local refId refLvl)) rest) <- body
      , refId == ident && refLvl == lvl && not (mentionsLocal ident lvl rest) ->
          let
            Tuple effStmts env1 = emitEffectStep codegenBlockStatements cb env binding outId outLvl
          in
            go (acc <> effStmts) mode env1 rest
    Nothing ->
      let
        rBind = cb.lowerExpr env binding
        Tuple bindId env1 = freshName RefStrict ident lvl rBind.env
        assignStmt = PyAssign (localVar (PyUserIdent bindId)) rBind.expr
      in
        go (acc <> rBind.stmts <> [ assignStmt ]) mode env1 body

mentionsLocal :: Maybe Ident -> Level -> TcoExpr -> Boolean
mentionsLocal ident lvl = check
  where
  check (TcoExpr _ syn) = case syn of
    Local i l -> i == ident && l == lvl
    other -> any check other

registerLocalTco :: Level -> CodegenEnv -> Tuple Ident TcoBinding -> CodegenEnv
registerLocalTco lvl env (Tuple freshId b) =
  let
    n = NonEmptyArray.length b.arguments
  in
    if n >= 2 then
      registerLocalWorker (CodegenLocal (Just b.name) lvl) (asUncurriedIdent freshId)
        (FnPureUncurried n)
        env
    else env

codegenBranches
  :: BlockCallbacks -> BlockMode -> CodegenEnv -> Array (Pair TcoExpr) -> TcoExpr -> Array PyStmt
codegenBranches cb mode env branches fallback = case Array.uncons branches of
  Nothing -> codegenBlockStatements cb mode env fallback
  Just { head: Pair condExpr bodyExpr, tail } ->
    let
      rCond = cb.lowerExpr env condExpr
      thenStmts = ensureNonEmpty (codegenBlockStatements cb mode rCond.env bodyExpr)
      elseStmts = codegenBranches cb mode rCond.env tail fallback
    in
      if alwaysExits thenStmts then
        rCond.stmts <> [ PyIf rCond.expr thenStmts [] ] <> elseStmts
      else
        rCond.stmts <> [ PyIf rCond.expr thenStmts elseStmts ]

alwaysExits :: Array PyStmt -> Boolean
alwaysExits stmts = case Array.last stmts of
  Just (PyReturn _) -> true
  Just PyBreak -> true
  Just PyContinue -> true
  Just (PyRaise _) -> true
  Just (PyIf _ t e) -> not (Array.null e) && alwaysExits t && alwaysExits e
  _ -> false

emitReturn :: BlockCallbacks -> Array PyStmt -> BlockMode -> CodegenEnv -> TcoExpr -> Array PyStmt
emitReturn cb acc mode env ex =
  let
    r = cb.lowerExpr env ex
  in
    emitFinalExpr (acc <> r.stmts) mode r.expr

emitFinalExpr :: Array PyStmt -> BlockMode -> PyExpr -> Array PyStmt
emitFinalExpr acc mode expr = case mode.return of
  Return -> acc <> codegenTcoReturn mode.tcoCatch expr
  AssignTo target -> Array.snoc acc (PyAssign (localVar target) expr)
  Discard -> Array.snoc acc (PyExprStmt expr)
  Continue -> acc <> [ PyExprStmt expr ]
  UntilBreak -> Array.snoc acc (PyIf expr [ PyBreak ] [])

matchTcoCall :: BlockMode -> ModuleName -> TcoExpr -> Maybe Tco.TcoPop
matchTcoCall mode currentModule = case _ of
  TcoExpr _ (Var q@(Qualified (Just mn) _)) | mn == currentModule ->
    Tco.popTcoScope (TcoTopLevel q) mode.tcoScope
  TcoExpr _ (Local ident lvl) ->
    Tco.popTcoScope (TcoLocal ident lvl) mode.tcoScope
  _ -> Nothing
