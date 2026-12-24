-- | Lower PBO statement blocks, Let/LetRec, Branches, Effects, and native Python loops.
module Pypurs.CodeGen.Convert.Block
  ( Lowered
  , BlockCallbacks
  , codegenBlockStatements
  , isLazyBinding
  , classifyFn
  , ensureNonEmpty
  ) where

import Prelude

import Data.Array as Array
import Data.Array.NonEmpty as NonEmptyArray
import Data.Foldable (any, foldl, foldr)
import Data.Maybe (Maybe(..))
import Data.Newtype (unwrap)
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
  , pureMode
  , pushTcoJoin
  , pushTcoScope
  , registerLocalWorker
  )
import Pypurs.CodeGen.Convert.Loops (tryEmitEffectLoop)
import Pypurs.CodeGen.Convert.Tco
  ( codegenTcoJump
  , codegenTcoMutualLoop
  , hasInnerTcoJoin
  , isTcoJoin
  , toTcoBindings
  , toTcoJoin
  )
import Pypurs.PyAst (PyExpr(..), PyIdent(..), PyStmt(..))
import Pypurs.RuntimeNames as RN
import PureScript.Backend.Optimizer.Codegen.Tco
  ( TcoAnalysis(..)
  , TcoExpr(..)
  , TcoRef(..)
  )
import PureScript.Backend.Optimizer.Codegen.Tco as Tco
import PureScript.Backend.Optimizer.CoreFn
  ( Ident
  , Literal(..)
  , ModuleName
  , Qualified(..)
  )
import PureScript.Backend.Optimizer.Syntax
  ( BackendEffect(..)
  , BackendSyntax(..)
  , Level
  , Pair(..)
  )

type Lowered = { stmts :: Array PyStmt, expr :: PyExpr, env :: CodegenEnv }

type BlockCallbacks =
  { lowerExpr :: CodegenEnv -> TcoExpr -> Lowered
  , lowerMany ::
      CodegenEnv
      -> Array TcoExpr
      -> { stmts :: Array PyStmt, exprs :: Array PyExpr, env :: CodegenEnv }
  }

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
      let
        Tuple effStmts env1 = emitEffectStep cb env eff ident lvl
      in
        go (acc <> effStmts) mode env1 body
    EffectPure a | mode.effect ->
      emitReturn cb acc mode env a
    EffectDefer a | mode.effect ->
      go acc mode env a
    PrimEffect pe | mode.effect ->
      let
        Tuple expr' stmts = emitPrimEffectExpr cb env pe
      in
        emitFinalExpr (acc <> stmts) mode expr'
    App fn args | mode.tco, Just pop <- matchTcoCall mode e.currentModule fn ->
      let
        rArgs = cb.lowerMany env (NonEmptyArray.toArray args)
      in
        acc <> rArgs.stmts <> codegenTcoJump pop rArgs.exprs
    App fn args
      | mode.effect
      , Just loopStmts <-
          tryEmitEffectLoop { lowerExpr: cb.lowerExpr, emitBlock: codegenBlockStatements cb }
            mode
            env
            fn
            (NonEmptyArray.toArray args) ->
          acc <> loopStmts
    UncurriedEffectApp fn args | mode.effect ->
      let
        rFn = cb.lowerExpr env fn
        rArgs = cb.lowerMany rFn.env args
      in
        emitFinalExpr (acc <> rFn.stmts <> rArgs.stmts) mode (PyCall rFn.expr rArgs.exprs)
    Typed _ inner ->
      go acc mode env inner
    _ ->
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
        isDirect = not (any (hasInnerTcoJoin tcoRefs <<< _.body) tco)
        loopMode = (pushTcoScope (Tuple tcoIdent tcoRefs) baseMode) { directTco = isDirect }
        envWorkers = foldl (registerLocalTco lvl) env2
          (NonEmptyArray.toArray (NonEmptyArray.zip tcoNames tco))
        loopStmts = codegenTcoMutualLoop (codegenBlockStatements cb) false loopMode envWorkers
          tcoIdent
          (NonEmptyArray.zip tcoNames tco)
        bodyMode = if isJoin then foldr pushTcoJoin mode locals else mode
      in
        go (acc <> loopStmts) bodyMode envWorkers body
    Nothing ->
      let
        group = map (\(Tuple id_ _) -> CodegenLocal (Just id_) lvl) (NonEmptyArray.toArray bindings)
        part = NonEmptyArray.partition (isLazyBinding curMod group) bindings
        resLazy = freshBindingGroup RefLazy lvl env part.no
        resStrict = freshBindingGroup RefStrict lvl resLazy.accum part.yes
        strictAcc = foldl
          ( \a item ->
              let
                r = emitLocalBinding cb a.env item
              in
                { env: r.env, stmts: a.stmts <> r.stmts }
          )
          { env: resStrict.accum, stmts: [] }
          resStrict.value
        lazyStmts = Array.concatMap (emitLazyLocalBinding cb strictAcc.env) resLazy.value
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
        joinBody = codegenBlockStatements cb mode resParams.accum join.body
        joinDef = PyDef
          { name: PyUserIdent joinId, params: pyParams, body: ensureNonEmpty joinBody }
      in
        go (Array.snoc acc joinDef) (pushTcoJoin (Tuple ident lvl) mode) env1 body
    Nothing ->
      let
        rBind = cb.lowerExpr env binding
        Tuple bindId env1 = freshName RefStrict ident lvl rBind.env
        assignStmt = PyAssign (localVar (PyUserIdent bindId)) rBind.expr
      in
        go (acc <> rBind.stmts <> [ assignStmt ]) mode env1 body

emitLocalBinding
  :: BlockCallbacks
  -> CodegenEnv
  -> Tuple Ident TcoExpr
  -> { env :: CodegenEnv, stmts :: Array PyStmt }
emitLocalBinding cb env (Tuple freshId ex) =
  let
    r = cb.lowerExpr env ex
    stmts = case Array.unsnoc r.stmts, r.expr of
      Just { init, last: PyDef d }, PyVar (Qualified Nothing eName) | d.name == eName ->
        case d.name of
          PyGenIdent _ -> Array.snoc init (PyDef (d { name = PyUserIdent freshId }))
          _ -> Array.snoc r.stmts (PyAssign (localVar (PyUserIdent freshId)) r.expr)
      _, _ -> Array.snoc r.stmts (PyAssign (localVar (PyUserIdent freshId)) r.expr)
  in
    { env: r.env, stmts }

emitLazyLocalBinding :: BlockCallbacks -> CodegenEnv -> Tuple Ident TcoExpr -> Array PyStmt
emitLazyLocalBinding cb env (Tuple freshId ex) =
  let
    initId = PySuffixedIdent freshId "init"
    lazyId = PySuffixedIdent freshId "lazy"
    body = codegenBlockStatements cb pureMode env ex
    initDef = PyDef { name: initId, params: [], body: ensureNonEmpty body }
    bindCall = PyRuntimeCall RN.bindingHelper [ PyStr (unwrap freshId), localVar initId ]
  in
    [ initDef, PyAssign (localVar lazyId) bindCall ]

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

emitEffectStep
  :: BlockCallbacks
  -> CodegenEnv
  -> TcoExpr
  -> Maybe Ident
  -> Level
  -> Tuple (Array PyStmt) CodegenEnv
emitEffectStep cb env rawEff mbIdent lvl =
  let
    eff = unwrapTyped rawEff
    Tuple resExpr stmts1 = case eff of
      TcoExpr _ (PrimEffect pe) -> emitPrimEffectExpr cb env pe
      TcoExpr _ (EffectPure a) ->
        let
          r = cb.lowerExpr env a
        in
          Tuple r.expr r.stmts
      TcoExpr _ (UncurriedEffectApp fn args) ->
        let
          rFn = cb.lowerExpr env fn
          rArgs = cb.lowerMany rFn.env args
        in
          Tuple (PyCall rFn.expr rArgs.exprs) (rFn.stmts <> rArgs.stmts)
      _ ->
        let
          r = cb.lowerExpr env eff
        in
          Tuple (PyCall r.expr []) r.stmts
    Tuple bindId env1 = freshName RefStrict mbIdent lvl env
  in
    Tuple (stmts1 <> [ PyAssign (localVar (PyUserIdent bindId)) resExpr ]) env1

unwrapTyped :: TcoExpr -> TcoExpr
unwrapTyped = case _ of
  TcoExpr _ (Typed _ inner) -> unwrapTyped inner
  other -> other

emitPrimEffectExpr
  :: BlockCallbacks -> CodegenEnv -> BackendEffect TcoExpr -> Tuple PyExpr (Array PyStmt)
emitPrimEffectExpr cb env = case _ of
  EffectRefNew v ->
    let
      r = cb.lowerExpr env v
    in
      Tuple (PyRuntimeCall RN.refClass [ r.expr ]) r.stmts
  EffectRefRead ref ->
    let
      r = cb.lowerExpr env ref
    in
      Tuple (PyAttr r.expr "value") r.stmts
  EffectRefWrite ref v ->
    let
      rRef = cb.lowerExpr env ref
      rVal = cb.lowerExpr rRef.env v
    in
      Tuple PyUnit (rRef.stmts <> rVal.stmts <> [ PyAssign (PyAttr rRef.expr "value") rVal.expr ])

emitReturn :: BlockCallbacks -> Array PyStmt -> BlockMode -> CodegenEnv -> TcoExpr -> Array PyStmt
emitReturn cb acc mode env ex =
  let
    r = cb.lowerExpr env ex
  in
    emitFinalExpr (acc <> r.stmts) mode r.expr

emitFinalExpr :: Array PyStmt -> BlockMode -> PyExpr -> Array PyStmt
emitFinalExpr acc mode expr = case mode.return of
  Return -> Array.snoc acc (PyReturn (Just expr))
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

classifyFn :: TcoExpr -> Maybe FnConv
classifyFn = case _ of
  TcoExpr _ (Typed _ inner) -> classifyFn inner
  TcoExpr _ (Abs args body) ->
    let
      n = NonEmptyArray.length args
    in
      case body of
        TcoExpr _ (EffectBind _ _ _ _) -> Just (FnEffectDirect n)
        TcoExpr _ (EffectPure _) -> Just (FnEffectDirect n)
        TcoExpr _ (EffectDefer _) -> Just (FnEffectDirect n)
        TcoExpr _ (PrimEffect _) -> Just (FnEffectDirect n)
        _ | n >= 2 -> Just (FnPureUncurried n)
        _ -> Nothing
  _ -> Nothing

isLazyBinding :: ModuleName -> Array CodegenRef -> Tuple Ident TcoExpr -> Boolean
isLazyBinding curMod group (Tuple id_ (TcoExpr _ expr)) = case expr of
  Typed _ inner -> isLazyBinding curMod group (Tuple id_ inner)
  Abs _ _ -> true
  UncurriedAbs _ _ -> true
  UncurriedEffectAbs _ _ -> true
  CtorDef _ _ _ _ -> true
  Lit (LitInt _) -> true
  Lit (LitNumber _) -> true
  Lit (LitString _) -> true
  Lit (LitChar _) -> true
  Lit (LitBoolean _) -> true
  _ -> false

ensureNonEmpty :: Array PyStmt -> Array PyStmt
ensureNonEmpty stmts = if Array.null stmts then [ PyPass ] else stmts
