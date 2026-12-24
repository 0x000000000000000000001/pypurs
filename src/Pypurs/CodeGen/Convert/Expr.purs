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
  , CodegenRef(..)
  , CodegenRefType(..)
  , FnConv(..)
  , asUncurriedIdent
  , codegenName
  , effectMode
  , freshNames
  , genFresh
  , localVar
  , pureMode
  , renameLocal
  , renameTopLevel
  )
import Pypurs.CodeGen.PrimOp (codegenPrimOp)
import Pypurs.PyAst (PyExpr(..), PyIdent(..), PyStmt(..))
import Pypurs.RuntimeNames as RN
import PureScript.Backend.Optimizer.Codegen.Tco (TcoExpr(..))
import PureScript.Backend.Optimizer.CoreFn
  ( Ident
  , Literal(..)
  , ModuleName
  , Prop(..)
  , Qualified(..)
  )
import PureScript.Backend.Optimizer.Syntax
  ( BackendAccessor(..)
  , BackendOperator(..)
  , BackendSyntax(..)
  , Level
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
  UncurriedEffectApp _ _ -> codegenEffectClosure env tcoExpr
  Accessor a acc -> codegenAccessor env a acc
  Update a props -> codegenUpdate env a props
  CtorDef _ _ tag [] -> pureExpr env (PyCall (localVar (PyCtorIdent tag)) [])
  CtorDef _ _ tag fields -> codegenCtorFactory env tag fields
  CtorSaturated qual _ _ _ [] -> codegenExpr env (TcoExpr mempty (Var qual))
  CtorSaturated (Qualified mbMod _) _ _ tag fields ->
    codegenCtorSaturated env (fromMaybe e.currentModule mbMod) tag (map snd fields)
  PrimOp op -> codegenPrimOpExpr env op
  PrimEffect _ -> codegenEffectClosure env tcoExpr
  PrimUndefined -> pureExpr env PyUnit
  Fail _ -> pureExpr env (PyRuntimeCall RN.failHelper [])
  Branch _ _ -> codegenPureBlock env tcoExpr
  LetRec _ _ _ -> codegenPureBlock env tcoExpr
  Let _ _ _ _ -> codegenPureBlock env tcoExpr
  EffectBind _ _ _ _ -> codegenEffectClosure env tcoExpr
  EffectPure _ -> codegenEffectClosure env tcoExpr
  EffectDefer _ -> codegenEffectClosure env tcoExpr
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
codegenApp env fn args = case lookupPureWorker env fn of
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
  let
    rFn = codegenExpr env fn
    rArgs = lowerMany rFn.env args
  in
    { stmts: rFn.stmts <> rArgs.stmts, expr: PyCall rFn.expr rArgs.exprs, env: rArgs.env }

codegenAbs :: CodegenEnv -> Array (Tuple (Maybe Ident) Level) -> TcoExpr -> Lowered
codegenAbs env params body =
  let
    res = freshNames RefStrict env params
    pyParams = map PyUserIdent res.value
    stmts = codegenBlockStatements pureMode res.accum body
  in
    codegenCurriedFunction env pyParams stmts

codegenUncurriedAbs
  :: CodegenEnv -> BlockMode -> Array (Tuple (Maybe Ident) Level) -> TcoExpr -> Lowered
codegenUncurriedAbs env mode params body =
  let
    res = freshNames RefStrict env params
    pyParams = map PyUserIdent res.value
    stmts = codegenBlockStatements mode res.accum body
  in
    case stmts of
      [ PyReturn (Just singleExpr) ] -> pureExpr env (PyLambda pyParams singleExpr)
      _ ->
        let
          Tuple fnId env' = genFresh "fn" env
        in
          { stmts: [ PyDef { name: fnId, params: pyParams, body: ensureNonEmpty stmts } ]
          , expr: localVar fnId
          , env: env'
          }

codegenCurriedFunction :: CodegenEnv -> Array PyIdent -> Array PyStmt -> Lowered
codegenCurriedFunction env params bodyStmts = case bodyStmts of
  [ PyReturn (Just singleExpr) ] ->
    pureExpr env (foldr (\p acc -> PyLambda [ p ] acc) singleExpr params)
  _ -> case Array.uncons params of
    Nothing ->
      let
        Tuple fnId env' = genFresh "fn" env
      in
        { stmts: [ PyDef { name: fnId, params: [], body: ensureNonEmpty bodyStmts } ]
        , expr: localVar fnId
        , env: env'
        }
    Just { head: p0, tail: rest } ->
      if Array.null rest then
        let
          Tuple fnId env' = genFresh "fn" env
        in
          { stmts: [ PyDef { name: fnId, params: [ p0 ], body: ensureNonEmpty bodyStmts } ]
          , expr: localVar fnId
          , env: env'
          }
      else
        let
          Tuple workerId env' = genFresh "fn" env
          workerDef = PyDef { name: workerId, params, body: ensureNonEmpty bodyStmts }
          callWorker = PyCall (localVar workerId) (map localVar params)
          curried = foldr (\p acc -> PyLambda [ p ] acc) callWorker params
        in
          { stmts: [ workerDef ], expr: curried, env: env' }

codegenAccessor :: CodegenEnv -> TcoExpr -> BackendAccessor -> Lowered
codegenAccessor env a acc =
  let
    r = codegenExpr env a
    expr = case acc of
      GetProp prop -> PyIndex r.expr (PyStr prop)
      GetCtorField _ _ _ _ _ ix -> PyAttr r.expr ("_" <> show ix)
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

codegenCtorFactory :: CodegenEnv -> Ident -> Array String -> Lowered
codegenCtorFactory env tag fields =
  let
    params = map (\i -> PyGenIdent ("_f" <> show i)) (Array.range 0 (Array.length fields - 1))
    ctorCall = PyCall (localVar (PyCtorIdent tag)) (map localVar params)
  in
    pureExpr env (foldr (\p acc -> PyLambda [ p ] acc) ctorCall params)

codegenCtorSaturated :: CodegenEnv -> ModuleName -> Ident -> Array TcoExpr -> Lowered
codegenCtorSaturated env@(CodegenEnv e) modName tag args =
  let
    rArgs = lowerMany env args
    qMod = if modName == e.currentModule then Nothing else Just modName
  in
    { stmts: rArgs.stmts
    , expr: PyCall (PyVar (Qualified qMod (PyCtorIdent tag))) rArgs.exprs
    , env: rArgs.env
    }

codegenPrimOpExpr :: CodegenEnv -> BackendOperator TcoExpr -> Lowered
codegenPrimOpExpr env@(CodegenEnv e) = case _ of
  Op1 u a ->
    let
      ra = codegenExpr env a
    in
      { stmts: ra.stmts, expr: codegenPrimOp e.currentModule (Op1 u ra.expr), env: ra.env }
  Op2 b a c ->
    let
      ra = codegenExpr env a
      rc = codegenExpr ra.env c
    in
      { stmts: ra.stmts <> rc.stmts
      , expr: codegenPrimOp e.currentModule (Op2 b ra.expr rc.expr)
      , env: rc.env
      }

codegenPureBlock :: CodegenEnv -> TcoExpr -> Lowered
codegenPureBlock env expr =
  let
    Tuple blkId env' = genFresh "blk" env
    body = codegenBlockStatements pureMode env' expr
  in
    { stmts: [ PyDef { name: blkId, params: [], body: ensureNonEmpty body } ]
    , expr: PyCall (localVar blkId) []
    , env: env'
    }

codegenEffectClosure :: CodegenEnv -> TcoExpr -> Lowered
codegenEffectClosure env expr =
  let
    Tuple effId env' = genFresh "eff" env
    body = codegenBlockStatements effectMode env' expr
  in
    { stmts: [ PyDef { name: effId, params: [], body: ensureNonEmpty body } ]
    , expr: localVar effId
    , env: env'
    }

lookupPureWorker :: CodegenEnv -> TcoExpr -> Maybe { worker :: PyExpr, arity :: Int }
lookupPureWorker (CodegenEnv e) = case _ of
  TcoExpr _ (Var qual@(Qualified mbMod ident)) ->
    case Map.lookup qual e.globalConvs of
      Just (FnPureUncurried n) ->
        let
          qMod = case mbMod of
            Just mn | mn == e.currentModule -> Nothing
            other -> other
        in
          Just { worker: PyVar (Qualified qMod (asUncurriedIdent ident)), arity: n }
      _ -> Nothing
  TcoExpr _ (Local mbId lvl) ->
    case Map.lookup (CodegenLocal mbId lvl) e.localConvs of
      Just { worker, conv: FnPureUncurried n } -> Just { worker: localVar worker, arity: n }
      _ -> Nothing
  _ -> Nothing
