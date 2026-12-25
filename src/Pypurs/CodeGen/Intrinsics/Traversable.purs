-- | General, semantics-preserving fast-path intrinsics for
-- | `Data.Traversable.traverseArrayImpl` over Identity, associative Const
-- | monoids, and Maybe Applicatives.
module Pypurs.CodeGen.Intrinsics.Traversable
  ( emitTraverseArray
  ) where

import Prelude

import Data.Array.NonEmpty as NonEmptyArray
import Data.Maybe (Maybe(..))
import Data.Tuple (Tuple(..))
import Pypurs.CodeGen.Convert.Env
  ( CodegenEnv(..)
  , CodegenRefType(..)
  , freshName
  , genFresh
  , localVar
  )
import Pypurs.CodeGen.Intrinsics.Array (isMaybeCtor, peelVar)
import Pypurs.CodeGen.Intrinsics.ArrayLoops
  ( ArrayCallbacks
  , Lowered
  , emitArrayMap
  , mkListBuilder
  , peelAbs1
  , peelAbs2
  )
import Pypurs.CodeGen.Intrinsics.String (bindIfComplex, lookupMaybeTag)
import Pypurs.CodeGen.PrimOp (codegenPrimOp)
import Pypurs.PyAst (PyBinaryOp(..), PyExpr(..), PyIdent(..), PyStmt(..))
import PureScript.Backend.Optimizer.Codegen.Tco (TcoExpr(..))
import PureScript.Backend.Optimizer.CoreFn (Ident(..), Literal(..), ModuleName(..), Qualified(..))
import PureScript.Backend.Optimizer.Syntax
  ( BackendAccessor(..)
  , BackendOperator(..)
  , BackendOperator1(..)
  , BackendOperator2(..)
  , BackendOperatorNum(..)
  , BackendSyntax(..)
  , Level
  , Pair(..)
  )

emitTraverseArray
  :: CodegenEnv
  -> ArrayCallbacks
  -> TcoExpr
  -> TcoExpr
  -> TcoExpr
  -> TcoExpr
  -> TcoExpr
  -> Maybe Lowered
emitTraverseArray env cb applyE mapE pureE fE xsE
  | isIdentityApp applyE && isIdentityApp mapE && isIdentityFn pureE =
      Just (emitArrayMap env cb fE xsE)
  | isConstMap mapE
  , Just initLit <- extractConstPure pureE
  , Just op2 <- extractAssocMonoidOp applyE initLit =
      Just (emitConstFold env cb op2 initLit fE xsE)
  | isMaybePure env pureE && isMaybeMap env mapE && isMaybeApply env applyE =
      Just (emitMaybeTraverse env cb fE xsE)
  | otherwise = Nothing

peelTyped :: TcoExpr -> TcoExpr
peelTyped = case _ of
  TcoExpr _ (Typed _ inner) -> peelTyped inner
  other -> other

isLocalLvl :: Level -> TcoExpr -> Boolean
isLocalLvl lvl expr = case peelTyped expr of
  TcoExpr _ (Local _ l) -> l == lvl
  _ -> false

isIdentityFn :: TcoExpr -> Boolean
isIdentityFn expr = case peelAbs1 expr of
  Just a1 -> isLocalLvl a1.pLvl a1.body
  Nothing -> false

isIdentityApp :: TcoExpr -> Boolean
isIdentityApp expr = case peelAbs2 expr of
  Just a2 -> case peelTyped a2.body of
    TcoExpr _ (App fn args) ->
      case NonEmptyArray.toArray args of
        [ arg ] -> isLocalLvl a2.p1Lvl fn && isLocalLvl a2.p2Lvl arg
        _ -> false
    _ -> false
  Nothing -> false

isConstMap :: TcoExpr -> Boolean
isConstMap expr = case peelAbs2 expr of
  Just a2 -> isLocalLvl a2.p2Lvl a2.body
  Nothing -> false

extractConstPure :: TcoExpr -> Maybe (Literal TcoExpr)
extractConstPure expr = case peelAbs1 expr of
  Just a1 -> case peelTyped a1.body of
    TcoExpr _ (Lit lit) -> Just lit
    _ -> Nothing
  Nothing -> Nothing

-- | Only strictly associative binary ops with an exact identity element (never
-- | IEEE-754 floating-point or non-exact Int multiplication).
extractAssocMonoidOp :: TcoExpr -> Literal TcoExpr -> Maybe BackendOperator2
extractAssocMonoidOp expr initLit = case peelAbs2 expr of
  Just a2 -> case peelTyped a2.body of
    TcoExpr _ (PrimOp (Op2 op lhs rhs))
      | isLocalLvl a2.p1Lvl lhs && isLocalLvl a2.p2Lvl rhs && matchesIdentity op initLit ->
          Just op
    _ -> Nothing
  Nothing -> Nothing

matchesIdentity :: BackendOperator2 -> Literal TcoExpr -> Boolean
matchesIdentity op lit = case op, lit of
  OpIntNum OpAdd, LitInt 0 -> true
  OpIntBitAnd, LitInt (-1) -> true
  OpIntBitOr, LitInt 0 -> true
  OpIntBitXor, LitInt 0 -> true
  OpBooleanAnd, LitBoolean true -> true
  OpBooleanOr, LitBoolean false -> true
  OpStringAppend, LitString "" -> true
  _, _ -> false

litToPy :: Literal TcoExpr -> PyExpr
litToPy = case _ of
  LitInt n -> PyInt n
  LitBoolean b -> PyBool b
  LitString s -> PyStr s
  _ -> PyInt 0

emitConstStep
  :: BackendOperator2
  -> PyIdent
  -> (PyExpr -> PyExpr)
  -> PyExpr
  -> CodegenEnv
  -> Tuple (Array PyStmt) CodegenEnv
emitConstStep op2 accId comb valExpr env =
  if op2 == OpBooleanAnd || op2 == OpBooleanOr then
    let
      Tuple valId env1 = genFresh "tv" env
    in
      Tuple
        [ PyAssign (localVar valId) valExpr
        , PyAssign (localVar accId) (comb (localVar valId))
        ]
        env1
  else
    Tuple [ PyAssign (localVar accId) (comb valExpr) ] env

emitConstFold
  :: CodegenEnv
  -> ArrayCallbacks
  -> BackendOperator2
  -> Literal TcoExpr
  -> TcoExpr
  -> TcoExpr
  -> Lowered
emitConstFold env@(CodegenEnv e) cb op2 initLit fE xsE =
  let
    rXs = cb.lowerExpr env xsE
    Tuple accId env1 = genFresh "tacc" rXs.env
    comb v = codegenPrimOp e.currentModule e.ctorMeta e.activeRegion (Op2 op2 (localVar accId) v)
  in
    case peelAbs1 fE of
      Just a1 ->
        let
          Tuple itemId env2 = freshName RefStrict a1.pId a1.pLvl env1
          rBody = cb.lowerExpr env2 a1.body
          Tuple assignStmts env3 = emitConstStep op2 accId comb rBody.expr rBody.env
          loopBody = rBody.stmts <> assignStmts
        in
          { stmts:
              rXs.stmts
                <>
                  [ PyAssign (localVar accId) (litToPy initLit)
                  , PyForIn (PyUserIdent itemId) rXs.expr loopBody
                  ]
          , expr: localVar accId
          , env: env3
          }
      Nothing ->
        let
          rf = cb.lowerExpr env1 fE
          Tuple fnv env2 = bindIfComplex "fn" rf.expr rf.env
          Tuple itemId env3 = genFresh "item" env2
          Tuple assignStmts env4 =
            emitConstStep op2 accId comb (PyCall fnv.expr [ localVar itemId ]) env3
        in
          { stmts:
              rXs.stmts <> rf.stmts <> fnv.stmts
                <>
                  [ PyAssign (localVar accId) (litToPy initLit)
                  , PyForIn itemId rXs.expr assignStmts
                  ]
          , expr: localVar accId
          , env: env4
          }

isMaybePure :: CodegenEnv -> TcoExpr -> Boolean
isMaybePure env expr = case isMaybeCtor env expr "Just" of
  Just _ -> true
  Nothing -> case peelAbs1 expr of
    Just a1 -> isJustConstructed a1.pLvl a1.body
    Nothing -> false

isJustConstructed :: Level -> TcoExpr -> Boolean
isJustConstructed lvl expr = case peelTyped expr of
  TcoExpr _
    ( CtorSaturated (Qualified (Just (ModuleName "Data.Maybe")) (Ident "Just")) _ _ _
        [ Tuple _ arg ]
    ) ->
    isLocalLvl lvl arg
  _ -> false

isMaybeTagTest :: String -> Level -> TcoExpr -> Boolean
isMaybeTagTest ctorName lvl expr = case peelTyped expr of
  TcoExpr _ (PrimOp (Op1 (OpIsTag (Qualified (Just (ModuleName "Data.Maybe")) (Ident c))) target)) ->
    c == ctorName && isLocalLvl lvl target
  _ -> false

isJustField0 :: Level -> TcoExpr -> Boolean
isJustField0 lvl expr = case peelTyped expr of
  TcoExpr _ (Accessor target (GetCtorField _ _ _ _ _ 0)) -> isLocalLvl lvl target
  _ -> false

isMaybeMap :: CodegenEnv -> TcoExpr -> Boolean
isMaybeMap env expr = case peelAbs2 expr of
  Nothing -> false
  Just a2 -> case peelTyped a2.body of
    TcoExpr _ (Branch branches fallback)
      | isMaybeNothing env fallback ->
          case NonEmptyArray.toArray branches of
            [ Pair cond body ] ->
              isMaybeTagTest "Just" a2.p2Lvl cond && isJustApp a2.p1Lvl a2.p2Lvl body
            _ -> false
    _ -> false

isJustApp :: Level -> Level -> TcoExpr -> Boolean
isJustApp fLvl xLvl expr = case peelTyped expr of
  TcoExpr _
    ( CtorSaturated (Qualified (Just (ModuleName "Data.Maybe")) (Ident "Just")) _ _ _
        [ Tuple _ arg ]
    ) ->
    case peelTyped arg of
      TcoExpr _ (App fn args) ->
        case NonEmptyArray.toArray args of
          [ a ] -> isLocalLvl fLvl fn && isJustField0 xLvl a
          _ -> false
      _ -> false
  _ -> false

isMaybeApply :: CodegenEnv -> TcoExpr -> Boolean
isMaybeApply env expr = case peelAbs2 expr of
  Nothing -> false
  Just a2 -> case peelTyped a2.body of
    TcoExpr _ (Branch branches _) ->
      case NonEmptyArray.toArray branches of
        [ Pair cJust bJust, Pair cNoth bNoth ] ->
          isMaybeTagTest "Just" a2.p1Lvl cJust
            && isMaybeTagTest "Nothing" a2.p1Lvl cNoth
            && isMaybeNothing env bNoth
            && isInnerMaybeApply env a2.p1Lvl a2.p2Lvl bJust
        [ Pair cJust bJust ] ->
          isMaybeTagTest "Just" a2.p1Lvl cJust && isInnerMaybeApply env a2.p1Lvl a2.p2Lvl bJust
        _ -> false
    _ -> false

isInnerMaybeApply :: CodegenEnv -> Level -> Level -> TcoExpr -> Boolean
isInnerMaybeApply env fLvl xLvl expr = case peelTyped expr of
  TcoExpr _ (Branch branches fallback) | isMaybeNothing env fallback ->
    case NonEmptyArray.toArray branches of
      [ Pair cond body ] ->
        isMaybeTagTest "Just" xLvl cond && isJustFieldApp fLvl xLvl body
      _ -> false
  _ -> false

isJustFieldApp :: Level -> Level -> TcoExpr -> Boolean
isJustFieldApp fLvl xLvl expr = case peelTyped expr of
  TcoExpr _
    ( CtorSaturated (Qualified (Just (ModuleName "Data.Maybe")) (Ident "Just")) _ _ _
        [ Tuple _ arg ]
    ) ->
    case peelTyped arg of
      TcoExpr _ (App fn args) ->
        case NonEmptyArray.toArray args of
          [ a ] -> isJustField0 fLvl fn && isJustField0 xLvl a
          _ -> false
      _ -> false
  _ -> false

isMaybeNothing :: CodegenEnv -> TcoExpr -> Boolean
isMaybeNothing env expr = case peelVar env expr of
  Just (Tuple "Data.Maybe" "Nothing") -> true
  _ -> false

emitMaybeTraverse :: CodegenEnv -> ArrayCallbacks -> TcoExpr -> TcoExpr -> Lowered
emitMaybeTraverse env cb fE xsE =
  let
    rXs = cb.lowerExpr env xsE
    nothingTag = lookupMaybeTag rXs.env "Nothing" 0
    justTag = lookupMaybeTag rXs.env "Just" 1
    Tuple outId env1 = genFresh "mtrav" rXs.env
    Tuple appId env2 = genFresh "app" env1
    Tuple okId env3 = genFresh "ok" env2
    Tuple valId env4 = genFresh "mv" env3
    mkStep pre expr' =
      pre
        <>
          [ PyAssign (localVar valId) expr'
          , PyIf (PyBinary PyEq (PyIndex (localVar valId) (PyInt 0)) (PyInt nothingTag))
              [ PyAssign (localVar okId) (PyBool false), PyBreak ]
              []
          , PyExprStmt (PyCall (localVar appId) [ PyIndex (localVar valId) (PyInt 1) ])
          ]
    built = case peelAbs1 fE of
      Just a1 | isLocalLvl a1.pLvl a1.body ->
        let
          Tuple itemId env5 = genFresh "item" env4
          loopBody =
            [ PyIf (PyBinary PyEq (PyIndex (localVar itemId) (PyInt 0)) (PyInt nothingTag))
                [ PyAssign (localVar okId) (PyBool false), PyBreak ]
                []
            , PyExprStmt (PyCall (localVar appId) [ PyIndex (localVar itemId) (PyInt 1) ])
            ]
        in
          mkListBuilder (rXs.stmts <> [ PyAssign (localVar okId) (PyBool true) ]) outId appId
            (PyForIn itemId rXs.expr loopBody)
            env5
      Just a1 ->
        let
          Tuple itemId env5 = freshName RefStrict a1.pId a1.pLvl env4
          rBody = cb.lowerExpr env5 a1.body
        in
          mkListBuilder (rXs.stmts <> [ PyAssign (localVar okId) (PyBool true) ]) outId appId
            (PyForIn (PyUserIdent itemId) rXs.expr (mkStep rBody.stmts rBody.expr))
            rBody.env
      Nothing ->
        let
          rf = cb.lowerExpr env4 fE
          Tuple fnv env5 = bindIfComplex "fn" rf.expr rf.env
          Tuple itemId env6 = genFresh "item" env5
        in
          mkListBuilder
            (rXs.stmts <> rf.stmts <> fnv.stmts <> [ PyAssign (localVar okId) (PyBool true) ])
            outId
            appId
            (PyForIn itemId rXs.expr (mkStep [] (PyCall fnv.expr [ localVar itemId ])))
            env6
  in
    built
      { expr = PyTernary (localVar okId)
          (PyTuple [ PyInt justTag, localVar outId ])
          (PyTuple [ PyInt nothingTag ])
      }
