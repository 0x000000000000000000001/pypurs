-- | Top-level binding emitters (uncurried, effect-direct, lazy, and plain) for Convert.
module Pypurs.CodeGen.Convert.Bindings
  ( emitTopClassified
  , emitTopLazy
  , peelTyped
  , ensureNonEmpty
  ) where

import Prelude

import Data.Array as Array
import Data.Array.NonEmpty as NonEmptyArray
import Data.Foldable (foldr)
import Data.Maybe (Maybe(..))
import Data.Newtype (unwrap)
import Pypurs.CodeGen.Convert.Env
  ( CodegenEnv
  , CodegenRefType(..)
  , FnConv(..)
  , asEffectIdent
  , asUncurriedIdent
  , effectMode
  , freshNames
  , localVar
  , pureMode
  )
import Pypurs.CodeGen.Convert.Expr (codegenBlockStatements, codegenExpr)
import Pypurs.PyAst (PyExpr(..), PyIdent(..), PyStmt(..))
import Pypurs.RuntimeNames as RN
import PureScript.Backend.Optimizer.Codegen.Tco (TcoExpr(..))
import PureScript.Backend.Optimizer.CoreFn (Ident)
import PureScript.Backend.Optimizer.Syntax (BackendSyntax(..))

emitTopClassified
  :: CodegenEnv -> Ident -> TcoExpr -> Maybe FnConv -> { env :: CodegenEnv, stmts :: Array PyStmt }
emitTopClassified env ident rawExpr conv =
  let
    tcoExpr = peelTyped rawExpr
  in
    case conv of
      Just (FnPureUncurried _) | TcoExpr _ (Abs args body) <- tcoExpr ->
        let
          res = freshNames RefStrict env args
          pyParams = map PyUserIdent (NonEmptyArray.toArray res.value)
          bodyStmts = codegenBlockStatements pureMode res.accum body
          workerId = asUncurriedIdent ident
          workerDef = PyDef { name: workerId, params: pyParams, body: ensureNonEmpty bodyStmts }
          curried = foldr (\p acc -> PyLambda [ p ] acc)
            (PyCall (localVar workerId) (map localVar pyParams))
            pyParams
        in
          { env, stmts: [ workerDef, PyAssign (localVar (PyUserIdent ident)) curried ] }
      Just (FnEffectDirect _) | TcoExpr _ (Abs args body) <- tcoExpr ->
        let
          res = freshNames RefStrict env args
          pyParams = map PyUserIdent (NonEmptyArray.toArray res.value)
          bodyStmts = codegenBlockStatements effectMode res.accum body
          workerId = asEffectIdent ident
          workerDef = PyDef { name: workerId, params: pyParams, body: ensureNonEmpty bodyStmts }
          thunk = PyLambda [] (PyCall (localVar workerId) (map localVar pyParams))
          curried = foldr (\p acc -> PyLambda [ p ] acc) thunk pyParams
        in
          { env, stmts: [ workerDef, PyAssign (localVar (PyUserIdent ident)) curried ] }
      _ -> case tcoExpr of
        TcoExpr _ (CtorDef _ _ tag []) ->
          { env
          , stmts:
              [ PyAssign (localVar (PyUserIdent ident)) (PyCall (localVar (PyCtorIdent tag)) []) ]
          }
        TcoExpr _ (Abs args body) | [ param ] <- NonEmptyArray.toArray args ->
          let
            res = freshNames RefStrict env [ param ]
            pyParams = map PyUserIdent res.value
            bodyStmts = codegenBlockStatements pureMode res.accum body
          in
            { env
            , stmts:
                [ PyDef
                    { name: PyUserIdent ident, params: pyParams, body: ensureNonEmpty bodyStmts }
                ]
            }
        _ ->
          let
            r = codegenExpr env tcoExpr
          in
            { env: r.env, stmts: r.stmts <> [ PyAssign (localVar (PyUserIdent ident)) r.expr ] }

emitTopLazy :: CodegenEnv -> Ident -> TcoExpr -> Array PyStmt
emitTopLazy env ident expr =
  let
    initId = PySuffixedIdent ident "init"
    lazyId = PySuffixedIdent ident "lazy"
    body = codegenBlockStatements pureMode env expr
    initDef = PyDef { name: initId, params: [], body: ensureNonEmpty body }
    bindCall = PyRuntimeCall RN.bindingHelper [ PyStr (unwrap ident), localVar initId ]
  in
    [ initDef, PyAssign (localVar lazyId) bindCall ]

peelTyped :: TcoExpr -> TcoExpr
peelTyped = case _ of
  TcoExpr _ (Typed _ inner) -> peelTyped inner
  other -> other

ensureNonEmpty :: Array PyStmt -> Array PyStmt
ensureNonEmpty stmts = if Array.null stmts then [ PyPass ] else stmts
