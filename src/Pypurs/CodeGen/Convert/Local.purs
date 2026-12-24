-- | Local binding, Effect step, and function classification helpers for Block lowering.
module Pypurs.CodeGen.Convert.Local
  ( Lowered
  , BlockCallbacks
  , emitLocalClassified
  , emitLocalBinding
  , emitLazyLocalBinding
  , emitEffectStep
  , emitPrimEffectExpr
  , unwrapTyped
  , classifyFn
  , isLazyBinding
  , ensureNonEmpty
  ) where

import Prelude

import Data.Array as Array
import Data.Array.NonEmpty as NonEmptyArray
import Data.Foldable (all, foldr)
import Data.Maybe (Maybe(..))
import Data.Newtype (unwrap)
import Data.Tuple (Tuple(..))
import Pypurs.CodeGen.Convert.Env
  ( BlockMode
  , CodegenEnv
  , CodegenRef
  , CodegenRefType(..)
  , FnConv(..)
  , ReturnMode(..)
  , asEffectIdent
  , asUncurriedIdent
  , effectMode
  , freshName
  , freshNames
  , localVar
  , lookupEffectWorker
  , pureMode
  )
import Pypurs.CodeGen.Convert.Loops (tryEmitEffectLoop)
import Pypurs.CodeGen.Intrinsics as Intrinsics
import Pypurs.PyAst (PyExpr(..), PyIdent(..), PyStmt(..))
import Pypurs.RuntimeNames as RN
import PureScript.Backend.Optimizer.Codegen.Tco (TcoExpr(..))
import PureScript.Backend.Optimizer.CoreFn (Ident, Literal(..), ModuleName, Qualified(..))
import PureScript.Backend.Optimizer.Syntax (BackendEffect(..), BackendSyntax(..), Level, Pair(..))

type Lowered = { stmts :: Array PyStmt, expr :: PyExpr, env :: CodegenEnv }

type BlockCallbacks =
  { lowerExpr :: CodegenEnv -> TcoExpr -> Lowered
  , lowerMany ::
      CodegenEnv
      -> Array TcoExpr
      -> { stmts :: Array PyStmt, exprs :: Array PyExpr, env :: CodegenEnv }
  }

emitLocalClassified
  :: (BlockCallbacks -> BlockMode -> CodegenEnv -> TcoExpr -> Array PyStmt)
  -> BlockCallbacks
  -> CodegenEnv
  -> Ident
  -> TcoExpr
  -> Maybe FnConv
  -> { env :: CodegenEnv, stmts :: Array PyStmt }
emitLocalClassified emitBlock cb env freshId rawEx = case _ of
  Just (FnPureUncurried _) | TcoExpr _ (Abs args body) <- unwrapTyped rawEx ->
    let
      res = freshNames RefStrict env args
      pyParams = map PyUserIdent (NonEmptyArray.toArray res.value)
      bodyStmts = emitBlock cb pureMode res.accum body
      workerId = asUncurriedIdent freshId
      workerDef = PyDef { name: workerId, params: pyParams, body: ensureNonEmpty bodyStmts }
      curried = foldr (\p a -> PyLambda [ p ] a)
        (PyCall (localVar workerId) (map localVar pyParams))
        pyParams
    in
      { env, stmts: [ workerDef, PyAssign (localVar (PyUserIdent freshId)) curried ] }
  Just (FnEffectDirect _) | TcoExpr _ (Abs args body) <- unwrapTyped rawEx ->
    let
      res = freshNames RefStrict env args
      pyParams = map PyUserIdent (NonEmptyArray.toArray res.value)
      bodyStmts = emitBlock cb effectMode res.accum body
      workerId = asEffectIdent freshId
      workerDef = PyDef { name: workerId, params: pyParams, body: ensureNonEmpty bodyStmts }
      thunk = PyLambda [] (PyCall (localVar workerId) (map localVar pyParams))
      curried = foldr (\p a -> PyLambda [ p ] a) thunk pyParams
    in
      { env, stmts: [ workerDef, PyAssign (localVar (PyUserIdent freshId)) curried ] }
  _ -> emitLocalBinding cb env (Tuple freshId rawEx)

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

emitLazyLocalBinding
  :: (BlockCallbacks -> BlockMode -> CodegenEnv -> TcoExpr -> Array PyStmt)
  -> BlockCallbacks
  -> CodegenEnv
  -> Tuple Ident TcoExpr
  -> Array PyStmt
emitLazyLocalBinding emitBlock cb env (Tuple freshId ex) =
  let
    initId = PySuffixedIdent freshId "init"
    lazyId = PySuffixedIdent freshId "lazy"
    body = emitBlock cb pureMode env ex
    initDef = PyDef { name: initId, params: [], body: ensureNonEmpty body }
    bindCall = PyRuntimeCall RN.bindingHelper [ PyStr (unwrap freshId), localVar initId ]
  in
    [ initDef, PyAssign (localVar lazyId) bindCall ]

emitEffectStep
  :: (BlockCallbacks -> BlockMode -> CodegenEnv -> TcoExpr -> Array PyStmt)
  -> BlockCallbacks
  -> CodegenEnv
  -> TcoExpr
  -> Maybe Ident
  -> Level
  -> Tuple (Array PyStmt) CodegenEnv
emitEffectStep emitBlock cb env rawEff mbIdent lvl =
  let
    eff = unwrapTyped rawEff
  in
    case eff of
      TcoExpr _ (App fn args)
        | Just loopStmts <-
            tryEmitEffectLoop { lowerExpr: cb.lowerExpr, emitBlock: emitBlock cb }
              (effectMode { return = Discard })
              env
              fn
              (NonEmptyArray.toArray args) ->
            let
              Tuple bindId env1 = freshName RefStrict mbIdent lvl env
            in
              Tuple (loopStmts <> [ PyAssign (localVar (PyUserIdent bindId)) PyUnit ]) env1
      TcoExpr _ (EffectBind _ _ _ _) -> emitInlineEffectBlock emitBlock cb env eff mbIdent lvl
      TcoExpr _ (EffectDefer _) -> emitInlineEffectBlock emitBlock cb env eff mbIdent lvl
      _ ->
        let
          r = lowerSingleEffect cb env eff
          Tuple bindId env1 = freshName RefStrict mbIdent lvl r.env
        in
          Tuple (r.stmts <> [ PyAssign (localVar (PyUserIdent bindId)) r.expr ]) env1

emitInlineEffectBlock
  :: (BlockCallbacks -> BlockMode -> CodegenEnv -> TcoExpr -> Array PyStmt)
  -> BlockCallbacks
  -> CodegenEnv
  -> TcoExpr
  -> Maybe Ident
  -> Level
  -> Tuple (Array PyStmt) CodegenEnv
emitInlineEffectBlock emitBlock cb env eff mbIdent lvl =
  let
    Tuple bindId env1 = freshName RefStrict mbIdent lvl env
    stmts = emitBlock cb (effectMode { return = AssignTo (PyUserIdent bindId) }) env1 eff
  in
    Tuple stmts env1

lowerSingleEffect :: BlockCallbacks -> CodegenEnv -> TcoExpr -> Lowered
lowerSingleEffect cb env = case _ of
  TcoExpr _ (PrimEffect pe) -> emitPrimEffectExpr cb env pe
  TcoExpr _ (EffectPure a) -> cb.lowerExpr env a
  TcoExpr _ (App fn args)
    | Just { worker, arity } <- lookupEffectWorker env fn
    , Array.length (NonEmptyArray.toArray args) == arity ->
        let
          rArgs = cb.lowerMany env (NonEmptyArray.toArray args)
        in
          { expr: PyCall worker rArgs.exprs, stmts: rArgs.stmts, env: rArgs.env }
  TcoExpr _ (UncurriedEffectApp fn args) ->
    case Intrinsics.tryUncurriedEffectIntrinsic env cb fn args of
      Just r -> r
      Nothing ->
        let
          rFn = cb.lowerExpr env fn
          rArgs = cb.lowerMany rFn.env args
        in
          { expr: PyCall rFn.expr rArgs.exprs, stmts: rFn.stmts <> rArgs.stmts, env: rArgs.env }
  eff ->
    let
      r0 = cb.lowerExpr env eff
    in
      r0 { expr = PyCall r0.expr [] }

unwrapTyped :: TcoExpr -> TcoExpr
unwrapTyped = case _ of
  TcoExpr _ (Typed _ inner) -> unwrapTyped inner
  other -> other

emitPrimEffectExpr :: BlockCallbacks -> CodegenEnv -> BackendEffect TcoExpr -> Lowered
emitPrimEffectExpr cb env = case _ of
  EffectRefNew v ->
    let
      r = cb.lowerExpr env v
    in
      r { expr = PyRuntimeCall RN.refClass [ r.expr ] }
  EffectRefRead ref ->
    let
      r = cb.lowerExpr env ref
    in
      r { expr = PyAttr r.expr "value" }
  EffectRefWrite ref v ->
    let
      rRef = cb.lowerExpr env ref
      rVal = cb.lowerExpr rRef.env v
    in
      { expr: PyUnit
      , stmts: rRef.stmts <> rVal.stmts <> [ PyAssign (PyAttr rRef.expr "value") rVal.expr ]
      , env: rVal.env
      }

classifyFn :: TcoExpr -> Maybe FnConv
classifyFn = case _ of
  TcoExpr _ (Typed _ inner) -> classifyFn inner
  TcoExpr _ (Abs args body) ->
    let
      n = NonEmptyArray.length args
    in
      if isEffectBody body then Just (FnEffectDirect n)
      else if n >= 2 then Just (FnPureUncurried n)
      else Nothing
  _ -> Nothing

isEffectBody :: TcoExpr -> Boolean
isEffectBody = case _ of
  TcoExpr _ (Typed _ inner) -> isEffectBody inner
  TcoExpr _ (EffectBind _ _ _ _) -> true
  TcoExpr _ (EffectPure _) -> true
  TcoExpr _ (EffectDefer _) -> true
  TcoExpr _ (PrimEffect _) -> true
  TcoExpr _ (UncurriedEffectApp _ _) -> true
  TcoExpr _ (Branch branches fallback) ->
    all (\(Pair _ b) -> isEffectBody b) branches && isEffectBody fallback
  TcoExpr _ (Let _ _ _ body) -> isEffectBody body
  _ -> false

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
