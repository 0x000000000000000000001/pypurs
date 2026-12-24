-- | Lower PBO TcoExpr expressions in expression position to Python 3.12+ AST.
module Pypurs.CodeGen.Convert.Expr
  ( codegenExpr
  , codegenBlockStatements
  , module BlockReExport
  ) where

import Prelude

import Data.Array as Array
import Data.Array.NonEmpty as NonEmptyArray
import Data.Foldable (foldl, foldr)
import Data.Map as Map
import Data.Maybe (Maybe(..), fromMaybe)
import Data.String.CodeUnits as SCU
import Data.Tuple (Tuple(..), snd)
import Pypurs.CodeGen.Convert.Block (Lowered, ensureNonEmpty)
import Pypurs.CodeGen.Convert.Block (classifyFn, isLazyBinding) as BlockReExport
import Pypurs.CodeGen.Convert.Block as Block
import Pypurs.CodeGen.Convert.Env
  ( BlockMode
  , CodegenEnv(..)
  , CodegenRefType(..)
  , codegenName
  , effectMode
  , freshName
  , freshNames
  , genFresh
  , localVar
  , lookupPureWorker
  , pureMode
  , renameLocal
  , renameTopLevel
  )
import Pypurs.CodeGen.Intrinsics as Intrinsics
import Pypurs.CodeGen.PrimOp (codegenPrimOp)
import Pypurs.PyAst (PyExpr(..), PyIdent(..), PyStmt(..), PyUnaryOp(..))
import Pypurs.RuntimeNames as RN
import PureScript.Backend.Optimizer.Codegen.Tco (TcoExpr(..))
import PureScript.Backend.Optimizer.CoreFn
  ( ConstructorType(..)
  , Ident
  , Literal(..)
  , ModuleName
  , Prop(..)
  , Qualified(..)
  )
import PureScript.Backend.Optimizer.Syntax
  ( BackendAccessor(..)
  , BackendOperator(..)
  , BackendOperator2(..)
  , BackendSyntax(..)
  , Level
  , Pair(..)
  )

codegenBlockStatements :: BlockMode -> CodegenEnv -> TcoExpr -> Array PyStmt
codegenBlockStatements mode env expr =
  Block.codegenBlockStatements { lowerExpr: codegenExpr, lowerMany } mode env expr

pureExpr :: CodegenEnv -> PyExpr -> Lowered
pureExpr env expr = { stmts: [], expr, env }

codegenExpr :: CodegenEnv -> TcoExpr -> Lowered
codegenExpr env@(CodegenEnv e) tcoExpr@(TcoExpr _ expr) = case expr of
  Var (Qualified (Just mn) ident) | mn == e.currentModule ->
    pureExpr env (codegenName (renameTopLevel ident env))
  Var qual -> pureExpr env (PyVar (PyUserIdent <$> qual))
  Local ident lvl -> pureExpr env (codegenName (renameLocal ident lvl env))
  Lit lit -> codegenLit env lit
  App fn args -> codegenApp env fn (NonEmptyArray.toArray args)
  TypeApp a _ -> codegenExpr env a
  Abs idents body -> codegenAbs env (NonEmptyArray.toArray idents) body
  UncurriedAbs idents body -> codegenUncurriedAbs env pureMode idents body
  UncurriedApp fn args -> codegenUncurriedApp env fn args
  UncurriedEffectAbs idents body -> codegenUncurriedAbs env effectMode idents body
  UncurriedEffectApp _ _ -> emitWrappedBlock "eff" effectMode false env tcoExpr
  Accessor a acc -> codegenAccessor env a acc
  Update a props -> codegenUpdate env a props
  CtorDef ct _ tag [] -> pureExpr env (ctorTupleExpr env e.currentModule ct tag [])
  CtorDef ct _ tag fields -> codegenCtorFactory env e.currentModule ct tag fields
  CtorSaturated qual _ _ _ [] -> codegenExpr env (TcoExpr mempty (Var qual))
  CtorSaturated (Qualified mbMod _) ct _ tag fields ->
    codegenCtorSaturated env (fromMaybe e.currentModule mbMod) ct tag (map snd fields)
  PrimOp op -> codegenPrimOpExpr env op
  PrimEffect _ -> emitWrappedBlock "eff" effectMode false env tcoExpr
  PrimUndefined -> pureExpr env PyUnit
  Fail _ -> pureExpr env (PyRuntimeCall RN.failHelper [])
  Branch branches fallback -> codegenBranchExpr env (NonEmptyArray.toArray branches) fallback
  Let ident lvl binding body -> codegenLetExpr env ident lvl binding body
  LetRec _ _ _ -> emitWrappedBlock "blk" pureMode true env tcoExpr
  EffectBind _ _ _ _ -> emitWrappedBlock "eff" effectMode false env tcoExpr
  EffectPure _ -> emitWrappedBlock "eff" effectMode false env tcoExpr
  EffectDefer _ -> emitWrappedBlock "eff" effectMode false env tcoExpr
  Typed _ a -> codegenExpr env a

codegenLit :: CodegenEnv -> Literal TcoExpr -> Lowered
codegenLit env = case _ of
  LitInt n -> pureExpr env (PyInt n)
  LitNumber n -> pureExpr env (PyFloat n)
  LitString s -> pureExpr env (PyStr s)
  LitChar c -> pureExpr env (PyStr (SCU.singleton c))
  LitBoolean b -> pureExpr env (PyBool b)
  LitArray xs ->
    let
      r = lowerMany env xs
    in
      { stmts: r.stmts, expr: PyList r.exprs, env: r.env }
  LitRecord props ->
    let
      r = lowerMany env (map (\(Prop _ v) -> v) props)
      keys = map (\(Prop k _) -> k) props
    in
      { stmts: r.stmts, expr: PyDict (Array.zip keys r.exprs), env: r.env }

lowerMany
  :: CodegenEnv
  -> Array TcoExpr
  -> { stmts :: Array PyStmt, exprs :: Array PyExpr, env :: CodegenEnv }
lowerMany env0 = foldl step { stmts: [], exprs: [], env: env0 }
  where
  step acc ex =
    let
      r = codegenExpr acc.env ex
    in
      { stmts: acc.stmts <> r.stmts, exprs: Array.snoc acc.exprs r.expr, env: r.env }

codegenApp :: CodegenEnv -> TcoExpr -> Array TcoExpr -> Lowered
codegenApp env fn args =
  case Intrinsics.tryPureIntrinsic env { lowerExpr: codegenExpr, lowerMany } fn args of
    Just r -> r
    Nothing -> case lookupPureWorker env fn of
      Just { worker, arity } | Array.length args >= arity ->
        let
          rArgs = lowerMany env args
          firstN = Array.take arity rArgs.exprs
          rest = Array.drop arity rArgs.exprs
          base = PyCall worker firstN
        in
          { stmts: rArgs.stmts, expr: foldl (\f a -> PyCall f [ a ]) base rest, env: rArgs.env }
      _ ->
        let
          rFn = codegenExpr env fn
          rArgs = lowerMany rFn.env args
        in
          { stmts: rFn.stmts <> rArgs.stmts
          , expr: foldl (\f a -> PyCall f [ a ]) rFn.expr rArgs.exprs
          , env: rArgs.env
          }

codegenUncurriedApp :: CodegenEnv -> TcoExpr -> Array TcoExpr -> Lowered
codegenUncurriedApp env fn args =
  case Intrinsics.tryUncurriedIntrinsic env { lowerExpr: codegenExpr, lowerMany } fn args of
    Just r -> r
    Nothing ->
      let
        rFn = codegenExpr env fn
        rArgs = lowerMany rFn.env args
      in
        { stmts: rFn.stmts <> rArgs.stmts, expr: PyCall rFn.expr rArgs.exprs, env: rArgs.env }

codegenAbs :: CodegenEnv -> Array (Tuple (Maybe Ident) Level) -> TcoExpr -> Lowered
codegenAbs env params body =
  let
    Tuple fnId env0 = genFresh "fn" env
    res = freshNames RefStrict env0 params
    pyParams = map PyUserIdent res.value
    stmts = codegenBlockStatements pureMode res.accum body
  in
    codegenCurriedFunction env0 fnId pyParams stmts

codegenUncurriedAbs
  :: CodegenEnv -> BlockMode -> Array (Tuple (Maybe Ident) Level) -> TcoExpr -> Lowered
codegenUncurriedAbs env mode params body =
  let
    Tuple fnId env0 = genFresh "fn" env
    res = freshNames RefStrict env0 params
    pyParams = map PyUserIdent res.value
    stmts = codegenBlockStatements mode res.accum body
  in
    case stmts of
      [ PyReturn (Just singleExpr) ] -> pureExpr env (PyLambda pyParams singleExpr)
      _ ->
        { stmts: [ PyDef { name: fnId, params: pyParams, body: ensureNonEmpty stmts } ]
        , expr: localVar fnId
        , env: env0
        }

codegenCurriedFunction :: CodegenEnv -> PyIdent -> Array PyIdent -> Array PyStmt -> Lowered
codegenCurriedFunction env fnId params bodyStmts = case bodyStmts of
  [ PyReturn (Just singleExpr) ] ->
    pureExpr env (foldr (\p acc -> PyLambda [ p ] acc) singleExpr params)
  _ -> case Array.uncons params of
    Nothing ->
      { stmts: [ PyDef { name: fnId, params: [], body: ensureNonEmpty bodyStmts } ]
      , expr: localVar fnId
      , env
      }
    Just { head: p0, tail: rest } ->
      if Array.null rest then
        { stmts: [ PyDef { name: fnId, params: [ p0 ], body: ensureNonEmpty bodyStmts } ]
        , expr: localVar fnId
        , env
        }
      else
        let
          workerDef = PyDef { name: fnId, params, body: ensureNonEmpty bodyStmts }
          callWorker = PyCall (localVar fnId) (map localVar params)
          curried = foldr (\p acc -> PyLambda [ p ] acc) callWorker params
        in
          { stmts: [ workerDef ], expr: curried, env }

codegenAccessor :: CodegenEnv -> TcoExpr -> BackendAccessor -> Lowered
codegenAccessor env a acc =
  let
    r = codegenExpr env a
    expr = case acc of
      GetProp prop -> PyIndex r.expr (PyStr prop)
      GetCtorField _ ProductType _ _ _ ix -> PyIndex r.expr (PyInt ix)
      GetCtorField _ SumType _ _ _ ix -> PyIndex r.expr (PyInt (ix + 1))
      GetIndex ix -> PyIndex r.expr (PyInt ix)
  in
    r { expr = expr }

codegenUpdate :: CodegenEnv -> TcoExpr -> Array (Prop TcoExpr) -> Lowered
codegenUpdate env base props =
  let
    rBase = codegenExpr env base
    rVals = lowerMany rBase.env (map (\(Prop _ v) -> v) props)
    pairs = Array.zip (map (\(Prop k _) -> k) props) rVals.exprs
  in
    { stmts: rBase.stmts <> rVals.stmts, expr: PyDictUpdate rBase.expr pairs, env: rVals.env }

ctorTupleExpr :: CodegenEnv -> ModuleName -> ConstructorType -> Ident -> Array PyExpr -> PyExpr
ctorTupleExpr (CodegenEnv e) modName ct tag args = case ct of
  ProductType -> PyTuple args
  SumType ->
    let
      tagNum = case Map.lookup (Qualified (Just modName) tag) e.ctorMeta of
        Just info -> info.tag
        Nothing -> 0
    in
      PyTuple (Array.cons (PyInt tagNum) args)

codegenCtorFactory
  :: CodegenEnv -> ModuleName -> ConstructorType -> Ident -> Array String -> Lowered
codegenCtorFactory env modName ct tag fields =
  let
    params = map (\i -> PyGenIdent ("_f" <> show i)) (Array.range 0 (Array.length fields - 1))
    ctorVal = ctorTupleExpr env modName ct tag (map localVar params)
  in
    pureExpr env (foldr (\p acc -> PyLambda [ p ] acc) ctorVal params)

codegenCtorSaturated
  :: CodegenEnv -> ModuleName -> ConstructorType -> Ident -> Array TcoExpr -> Lowered
codegenCtorSaturated env modName ct tag args =
  let
    rArgs = lowerMany env args
  in
    { stmts: rArgs.stmts
    , expr: ctorTupleExpr rArgs.env modName ct tag rArgs.exprs
    , env: rArgs.env
    }

codegenPrimOpExpr :: CodegenEnv -> BackendOperator TcoExpr -> Lowered
codegenPrimOpExpr env@(CodegenEnv e) = case _ of
  Op1 u a ->
    let
      ra = codegenExpr env a
    in
      { stmts: ra.stmts
      , expr: codegenPrimOp e.currentModule e.ctorMeta (Op1 u ra.expr)
      , env: ra.env
      }
  Op2 OpBooleanAnd a c -> codegenShortCircuit env false a c
  Op2 OpBooleanOr a c -> codegenShortCircuit env true a c
  Op2 b a c ->
    let
      ra = codegenExpr env a
      rc = codegenExpr ra.env c
    in
      { stmts: ra.stmts <> rc.stmts
      , expr: codegenPrimOp e.currentModule e.ctorMeta (Op2 b ra.expr rc.expr)
      , env: rc.env
      }

codegenShortCircuit :: CodegenEnv -> Boolean -> TcoExpr -> TcoExpr -> Lowered
codegenShortCircuit env@(CodegenEnv e) isOr a c =
  let
    ra = codegenExpr env a
    rc = codegenExpr ra.env c
    op = if isOr then OpBooleanOr else OpBooleanAnd
  in
    if Array.null rc.stmts then
      { stmts: ra.stmts
      , expr: codegenPrimOp e.currentModule e.ctorMeta (Op2 op ra.expr rc.expr)
      , env: rc.env
      }
    else
      let
        Tuple resVar env2 = genFresh (if isOr then "or" else "and") rc.env
        guardCond = if isOr then PyUnary PyNot ra.expr else ra.expr
      in
        { stmts:
            ra.stmts
              <>
                [ PyAssign (localVar resVar) (PyBool isOr)
                , PyIf guardCond (rc.stmts <> [ PyAssign (localVar resVar) rc.expr ]) []
                ]
        , expr: localVar resVar
        , env: env2
        }

codegenLetExpr :: CodegenEnv -> Maybe Ident -> Level -> TcoExpr -> TcoExpr -> Lowered
codegenLetExpr env ident lvl binding body =
  let
    rBind = codegenExpr env binding
    Tuple bindId env1 = freshName RefStrict ident lvl rBind.env
    rBody = codegenExpr env1 body
  in
    { stmts: rBind.stmts <> [ PyAssign (localVar (PyUserIdent bindId)) rBind.expr ] <> rBody.stmts
    , expr: rBody.expr
    , env: rBody.env
    }

codegenBranchExpr :: CodegenEnv -> Array (Pair TcoExpr) -> TcoExpr -> Lowered
codegenBranchExpr env branches fallback = case tryPureTernary env branches fallback of
  Just res -> res
  Nothing ->
    let
      Tuple resVar env0 = genFresh "br" env
      res = emitBranchChain env0 resVar branches fallback
    in
      { stmts: res.stmts, expr: localVar resVar, env: res.env }

tryPureTernary :: CodegenEnv -> Array (Pair TcoExpr) -> TcoExpr -> Maybe Lowered
tryPureTernary env0 branches fallback = case Array.uncons branches of
  Nothing ->
    let
      rf = codegenExpr env0 fallback
    in
      if Array.null rf.stmts then Just rf else Nothing
  Just { head: Pair c0 b0, tail } ->
    let
      rc0 = codegenExpr env0 c0
      rb0 = codegenExpr rc0.env b0
    in
      if not (Array.null rb0.stmts) then Nothing
      else map
        (\rt -> { stmts: rc0.stmts, expr: PyTernary rc0.expr rb0.expr rt.expr, env: rt.env })
        (goPure rb0.env tail fallback)
  where
  goPure env bs fb = case Array.uncons bs of
    Nothing ->
      let
        rf = codegenExpr env fb
      in
        if Array.null rf.stmts then Just rf else Nothing
    Just { head: Pair c b, tail } ->
      let
        rc = codegenExpr env c
        rb = codegenExpr rc.env b
      in
        if not (Array.null rc.stmts) || not (Array.null rb.stmts) then Nothing
        else map
          (\rt -> { stmts: [], expr: PyTernary rc.expr rb.expr rt.expr, env: rt.env })
          (goPure rb.env tail fb)

emitBranchChain
  :: CodegenEnv
  -> PyIdent
  -> Array (Pair TcoExpr)
  -> TcoExpr
  -> { stmts :: Array PyStmt, env :: CodegenEnv }
emitBranchChain env target branches fallback = case Array.uncons branches of
  Nothing ->
    let
      rf = codegenExpr env fallback
    in
      { stmts: rf.stmts <> [ PyAssign (localVar target) rf.expr ], env: rf.env }
  Just { head: Pair c b, tail } ->
    let
      rc = codegenExpr env c
      rb = codegenExpr rc.env b
      rt = emitBranchChain rb.env target tail fallback
      thenStmts = rb.stmts <> [ PyAssign (localVar target) rb.expr ]
    in
      { stmts: rc.stmts <> [ PyIf rc.expr thenStmts rt.stmts ], env: rt.env }

emitWrappedBlock :: String -> BlockMode -> Boolean -> CodegenEnv -> TcoExpr -> Lowered
emitWrappedBlock tag mode callNow env expr =
  let
    Tuple fnId env' = genFresh tag env
    body = codegenBlockStatements mode env' expr
    fnExpr = localVar fnId
  in
    { stmts: [ PyDef { name: fnId, params: [], body: ensureNonEmpty body } ]
    , expr: if callNow then PyCall fnExpr [] else fnExpr
    , env: env'
    }
