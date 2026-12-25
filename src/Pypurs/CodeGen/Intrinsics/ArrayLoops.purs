-- | Inlined Python loop intrinsics for array maps, filters, zips, folds, and predicates.
module Pypurs.CodeGen.Intrinsics.ArrayLoops
  ( ArrayCallbacks
  , Lowered
  , emitConcat
  , emitArrayMap
  , emitMapWithIndexArray
  , emitFilterArray
  , emitAnyAllArray
  , emitZipWithArray
  , emitFoldlArray
  , emitFoldrArray
  , mkListBuilder
  , peelAbs1
  , peelAbs2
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
  , lookupPureWorker
  )
import Pypurs.CodeGen.Intrinsics.String (bindIfComplex)
import Pypurs.CodeGen.PrimOp (codegenPrimOp)
import Pypurs.PyAst (PyExpr(..), PyIdent(..), PyStmt(..), PyUnaryOp(..))
import PureScript.Backend.Optimizer.Codegen.Tco (TcoExpr(..))
import PureScript.Backend.Optimizer.CoreFn (Ident(..), ModuleName(..), Qualified(..))
import PureScript.Backend.Optimizer.Syntax
  ( BackendOperator(..)
  , BackendOperator2(..)
  , BackendOperatorNum(..)
  , BackendOperatorOrd(..)
  , BackendSyntax(..)
  , Level
  )

type Lowered = { stmts :: Array PyStmt, expr :: PyExpr, env :: CodegenEnv }

type ArrayCallbacks =
  { lowerExpr :: CodegenEnv -> TcoExpr -> Lowered
  , lowerMany ::
      CodegenEnv
      -> Array TcoExpr
      -> { stmts :: Array PyStmt, exprs :: Array PyExpr, env :: CodegenEnv }
  }

emitConcat :: CodegenEnv -> ArrayCallbacks -> TcoExpr -> Lowered
emitConcat env cb xss =
  let
    rXss = cb.lowerExpr env xss
    Tuple outId env1 = genFresh "cat" rXss.env
    Tuple subId env2 = genFresh "sub" env1
    extStmt = PyExprStmt (PyCall (PyAttr (localVar outId) "extend") [ localVar subId ])
  in
    { stmts: rXss.stmts <>
        [ PyAssign (localVar outId) (PyList []), PyForIn subId rXss.expr [ extStmt ] ]
    , expr: localVar outId
    , env: env2
    }

emitArrayMap :: CodegenEnv -> ArrayCallbacks -> TcoExpr -> TcoExpr -> Lowered
emitArrayMap env cb f xs = case peelAbs1 f of
  Just a1 ->
    let
      rXs = cb.lowerExpr env xs
      Tuple outId env1 = genFresh "map" rXs.env
      Tuple appId env2 = genFresh "app" env1
      Tuple itemId env3 = freshName RefStrict a1.pId a1.pLvl env2
      rBody = cb.lowerExpr env3 a1.body
      loopBody = rBody.stmts <> [ PyExprStmt (PyCall (localVar appId) [ rBody.expr ]) ]
    in
      mkListBuilder rXs.stmts outId appId (PyForIn (PyUserIdent itemId) rXs.expr loopBody) rBody.env
  Nothing ->
    let
      rf = cb.lowerExpr env f
      rxs = cb.lowerExpr rf.env xs
    in
      { stmts: rf.stmts <> rxs.stmts
      , expr: PyCall (PyRaw "list") [ PyCall (PyRaw "map") [ rf.expr, rxs.expr ] ]
      , env: rxs.env
      }

emitMapWithIndexArray :: CodegenEnv -> ArrayCallbacks -> TcoExpr -> TcoExpr -> Lowered
emitMapWithIndexArray env cb f xs =
  let
    rXs = cb.lowerExpr env xs
    Tuple xsv env1 = bindIfComplex "xs" rXs.expr rXs.env
    Tuple outId env2 = genFresh "mapi" env1
    Tuple appId env3 = genFresh "app" env2
    lenExpr = PyCall (PyRaw "len") [ xsv.expr ]
    pre = rXs.stmts <> xsv.stmts
  in
    case peelAbs2 f of
      Just a2 ->
        let
          Tuple idxId env4 = freshName RefStrict a2.p1Id a2.p1Lvl env3
          Tuple itemId env5 = freshName RefStrict a2.p2Id a2.p2Lvl env4
          rBody = cb.lowerExpr env5 a2.body
          bindItem = PyAssign (localVar (PyUserIdent itemId))
            (PyIndex xsv.expr (localVar (PyUserIdent idxId)))
          loopBody = [ bindItem ] <> rBody.stmts
            <> [ PyExprStmt (PyCall (localVar appId) [ rBody.expr ]) ]
        in
          mkListBuilder pre outId appId
            (PyForRange (PyUserIdent idxId) (PyInt 0) lenExpr loopBody)
            rBody.env
      Nothing ->
        let
          Tuple idxId env4 = genFresh "i" env3
          rCall = emitCall2 env4 cb f (localVar idxId) (PyIndex xsv.expr (localVar idxId))
        in
          mkListBuilder (pre <> rCall.preStmts) outId appId
            ( PyForRange idxId (PyInt 0) lenExpr
                [ PyExprStmt (PyCall (localVar appId) [ rCall.expr ]) ]
            )
            rCall.env

emitFilterArray :: CodegenEnv -> ArrayCallbacks -> TcoExpr -> TcoExpr -> Lowered
emitFilterArray env cb pE xsE =
  let
    rXs = cb.lowerExpr env xsE
    Tuple outId env1 = genFresh "flt" rXs.env
    Tuple appId env2 = genFresh "app" env1
  in
    case peelAbs1 pE of
      Just a1 ->
        let
          Tuple itemId env3 = freshName RefStrict a1.pId a1.pLvl env2
          rBody = cb.lowerExpr env3 a1.body
          itemVar = localVar (PyUserIdent itemId)
          loopBody = rBody.stmts
            <> [ PyIf rBody.expr [ PyExprStmt (PyCall (localVar appId) [ itemVar ]) ] [] ]
        in
          mkListBuilder rXs.stmts outId appId (PyForIn (PyUserIdent itemId) rXs.expr loopBody)
            rBody.env
      Nothing ->
        let
          rp = cb.lowerExpr env2 pE
          Tuple pv env3 = bindIfComplex "pred" rp.expr rp.env
          Tuple itemId env4 = genFresh "item" env3
          loopBody =
            [ PyIf (PyCall pv.expr [ localVar itemId ])
                [ PyExprStmt (PyCall (localVar appId) [ localVar itemId ]) ]
                []
            ]
        in
          mkListBuilder (rXs.stmts <> rp.stmts <> pv.stmts) outId appId
            (PyForIn itemId rXs.expr loopBody)
            env4

emitAnyAllArray :: CodegenEnv -> ArrayCallbacks -> Boolean -> TcoExpr -> TcoExpr -> Lowered
emitAnyAllArray env cb isAny pE xsE =
  let
    rXs = cb.lowerExpr env xsE
    Tuple resId env1 = genFresh (if isAny then "any" else "all") rXs.env
    mkCheck cond =
      let
        test = if isAny then cond else PyUnary PyNot cond
      in
        PyIf test [ PyAssign (localVar resId) (PyBool isAny), PyBreak ] []
  in
    case peelAbs1 pE of
      Just a1 ->
        let
          Tuple itemId env2 = freshName RefStrict a1.pId a1.pLvl env1
          rBody = cb.lowerExpr env2 a1.body
        in
          { stmts:
              rXs.stmts
                <>
                  [ PyAssign (localVar resId) (PyBool (not isAny))
                  , PyForIn (PyUserIdent itemId) rXs.expr (rBody.stmts <> [ mkCheck rBody.expr ])
                  ]
          , expr: localVar resId
          , env: rBody.env
          }
      Nothing ->
        let
          rp = cb.lowerExpr env1 pE
          Tuple pv env2 = bindIfComplex "pred" rp.expr rp.env
          Tuple itemId env3 = genFresh "item" env2
        in
          { stmts:
              rXs.stmts <> rp.stmts <> pv.stmts
                <>
                  [ PyAssign (localVar resId) (PyBool (not isAny))
                  , PyForIn itemId rXs.expr [ mkCheck (PyCall pv.expr [ localVar itemId ]) ]
                  ]
          , expr: localVar resId
          , env: env3
          }

emitZipWithArray :: CodegenEnv -> ArrayCallbacks -> TcoExpr -> TcoExpr -> TcoExpr -> Lowered
emitZipWithArray env cb fE xsE ysE =
  let
    rXs = cb.lowerExpr env xsE
    rYs = cb.lowerExpr rXs.env ysE
    Tuple xsv env1 = bindIfComplex "xs" rXs.expr rYs.env
    Tuple ysv env2 = bindIfComplex "ys" rYs.expr env1
    Tuple outId env3 = genFresh "zip" env2
    Tuple appId env4 = genFresh "app" env3
    Tuple idxId env5 = genFresh "i" env4
    nExpr = PyCall (PyRaw "min")
      [ PyCall (PyRaw "len") [ xsv.expr ], PyCall (PyRaw "len") [ ysv.expr ] ]
    xAt = PyIndex xsv.expr (localVar idxId)
    yAt = PyIndex ysv.expr (localVar idxId)
    pre = rXs.stmts <> rYs.stmts <> xsv.stmts <> ysv.stmts
  in
    case peelAbs2 fE of
      Just a2 ->
        let
          Tuple p1Id env6 = freshName RefStrict a2.p1Id a2.p1Lvl env5
          Tuple p2Id env7 = freshName RefStrict a2.p2Id a2.p2Lvl env6
          rBody = cb.lowerExpr env7 a2.body
          loopBody =
            [ PyAssign (localVar (PyUserIdent p1Id)) xAt
            , PyAssign (localVar (PyUserIdent p2Id)) yAt
            ]
              <> rBody.stmts
              <> [ PyExprStmt (PyCall (localVar appId) [ rBody.expr ]) ]
        in
          mkListBuilder pre outId appId (PyForRange idxId (PyInt 0) nExpr loopBody) rBody.env
      Nothing ->
        let
          rCall = emitCall2 env5 cb fE xAt yAt
        in
          mkListBuilder (pre <> rCall.preStmts) outId appId
            ( PyForRange idxId (PyInt 0) nExpr
                [ PyExprStmt (PyCall (localVar appId) [ rCall.expr ]) ]
            )
            rCall.env

emitFoldlArray :: CodegenEnv -> ArrayCallbacks -> TcoExpr -> TcoExpr -> TcoExpr -> Lowered
emitFoldlArray env cb f init xs = emitFoldArray true env cb f init xs

emitFoldrArray :: CodegenEnv -> ArrayCallbacks -> TcoExpr -> TcoExpr -> TcoExpr -> Lowered
emitFoldrArray env cb f init xs = emitFoldArray false env cb f init xs

emitFoldArray
  :: Boolean -> CodegenEnv -> ArrayCallbacks -> TcoExpr -> TcoExpr -> TcoExpr -> Lowered
emitFoldArray isLeft env cb f init xs =
  let
    rInit = cb.lowerExpr env init
    rXs = cb.lowerExpr rInit.env xs
    iterExpr = if isLeft then rXs.expr else PyCall (PyRaw "reversed") [ rXs.expr ]
  in
    case peelAbs2 f of
      Just a2 ->
        let
          Tuple p1Id env1 = freshName RefStrict a2.p1Id a2.p1Lvl rXs.env
          Tuple p2Id env2 = freshName RefStrict a2.p2Id a2.p2Lvl env1
          accId = if isLeft then p1Id else p2Id
          itemId = if isLeft then p2Id else p1Id
          rBody = cb.lowerExpr env2 a2.body
          loopBody = rBody.stmts <> [ PyAssign (localVar (PyUserIdent accId)) rBody.expr ]
        in
          { stmts:
              rInit.stmts <> rXs.stmts
                <>
                  [ PyAssign (localVar (PyUserIdent accId)) rInit.expr
                  , PyForIn (PyUserIdent itemId) iterExpr loopBody
                  ]
          , expr: localVar (PyUserIdent accId)
          , env: rBody.env
          }
      Nothing ->
        let
          Tuple accId env1 = genFresh "acc" rXs.env
          Tuple itemId env2 = genFresh "item" env1
          arg1 = if isLeft then localVar accId else localVar itemId
          arg2 = if isLeft then localVar itemId else localVar accId
          rCall = emitCall2 env2 cb f arg1 arg2
        in
          { stmts:
              rInit.stmts <> rXs.stmts <> rCall.preStmts
                <>
                  [ PyAssign (localVar accId) rInit.expr
                  , PyForIn itemId iterExpr [ PyAssign (localVar accId) rCall.expr ]
                  ]
          , expr: localVar accId
          , env: rCall.env
          }

emitCall2
  :: CodegenEnv
  -> ArrayCallbacks
  -> TcoExpr
  -> PyExpr
  -> PyExpr
  -> { preStmts :: Array PyStmt, expr :: PyExpr, env :: CodegenEnv }
emitCall2 env@(CodegenEnv e) cb f arg1 arg2 = case matchPurePrim2 f of
  Just op2 ->
    { preStmts: []
    , expr: codegenPrimOp e.currentModule e.ctorMeta e.activeRegion (Op2 op2 arg1 arg2)
    , env
    }
  Nothing -> case lookupPureWorker env f of
    Just { worker, arity: 2 } ->
      { preStmts: [], expr: PyCall worker [ arg1, arg2 ], env }
    _ ->
      let
        rf = cb.lowerExpr env f
        Tuple fnv env1 = bindIfComplex "fn" rf.expr rf.env
      in
        { preStmts: rf.stmts <> fnv.stmts
        , expr: PyCall (PyCall fnv.expr [ arg1 ]) [ arg2 ]
        , env: env1
        }

matchPurePrim2 :: TcoExpr -> Maybe BackendOperator2
matchPurePrim2 = case _ of
  TcoExpr _ (Typed _ inner) -> matchPurePrim2 inner
  TcoExpr _ (Var (Qualified (Just (ModuleName mn)) (Ident fn))) -> case mn, fn of
    "Data.Semiring", "intAdd" -> Just (OpIntNum OpAdd)
    "Data.Semiring", "intMul" -> Just (OpIntNum OpMultiply)
    "Data.Semiring", "numAdd" -> Just (OpNumberNum OpAdd)
    "Data.Semiring", "numMul" -> Just (OpNumberNum OpMultiply)
    "Data.Ring", "intSub" -> Just (OpIntNum OpSubtract)
    "Data.Ring", "numSub" -> Just (OpNumberNum OpSubtract)
    "Data.EuclideanRing", "intDiv" -> Just (OpIntNum OpDivide)
    "Data.EuclideanRing", "intMod" -> Just (OpIntNum OpMod)
    "Data.EuclideanRing", "numDiv" -> Just (OpNumberNum OpDivide)
    "Data.Semigroup", "concatString" -> Just OpStringAppend
    "Data.HeytingAlgebra", "boolConj" -> Just OpBooleanAnd
    "Data.HeytingAlgebra", "boolDisj" -> Just OpBooleanOr
    "Data.Eq", "eqIntImpl" -> Just (OpIntOrd OpEq)
    "Data.Eq", "eqNumberImpl" -> Just (OpNumberOrd OpEq)
    "Data.Eq", "eqStringImpl" -> Just (OpStringOrd OpEq)
    "Data.Eq", "eqBooleanImpl" -> Just (OpBooleanOrd OpEq)
    "Data.Eq", "eqCharImpl" -> Just (OpCharOrd OpEq)
    "Data.Int.Bits", "and" -> Just OpIntBitAnd
    "Data.Int.Bits", "or" -> Just OpIntBitOr
    "Data.Int.Bits", "xor" -> Just OpIntBitXor
    "Data.Int.Bits", "shl" -> Just OpIntBitShiftLeft
    "Data.Int.Bits", "shr" -> Just OpIntBitShiftRight
    "Data.Int.Bits", "zshr" -> Just OpIntBitZeroFillShiftRight
    _, _ -> Nothing
  _ -> Nothing

mkListBuilder :: Array PyStmt -> PyIdent -> PyIdent -> PyStmt -> CodegenEnv -> Lowered
mkListBuilder pre outId appId loopStmt env =
  { stmts:
      pre
        <>
          [ PyAssign (localVar outId) (PyList [])
          , PyAssign (localVar appId) (PyAttr (localVar outId) "append")
          , loopStmt
          ]
  , expr: localVar outId
  , env
  }

peelAbs1 :: TcoExpr -> Maybe { pId :: Maybe Ident, pLvl :: Level, body :: TcoExpr }
peelAbs1 = case _ of
  TcoExpr _ (Typed _ inner) -> peelAbs1 inner
  TcoExpr _ (Abs params body) -> case NonEmptyArray.toArray params of
    [ Tuple pId pLvl ] -> Just { pId, pLvl, body }
    _ -> Nothing
  _ -> Nothing

peelAbs2
  :: TcoExpr
  -> Maybe
       { p1Id :: Maybe Ident
       , p1Lvl :: Level
       , p2Id :: Maybe Ident
       , p2Lvl :: Level
       , body :: TcoExpr
       }
peelAbs2 = case _ of
  TcoExpr _ (Typed _ inner) -> peelAbs2 inner
  TcoExpr _ (Abs params body) -> case NonEmptyArray.toArray params of
    [ Tuple p1Id p1Lvl, Tuple p2Id p2Lvl ] -> Just { p1Id, p1Lvl, p2Id, p2Lvl, body }
    [ Tuple p1Id p1Lvl ] -> case peelAbs1 body of
      Just inner ->
        Just { p1Id, p1Lvl, p2Id: inner.pId, p2Lvl: inner.pLvl, body: inner.body }
      Nothing -> Nothing
    _ -> Nothing
  _ -> Nothing
