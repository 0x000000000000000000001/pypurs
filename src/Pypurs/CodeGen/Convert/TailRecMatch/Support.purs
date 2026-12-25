-- | Shared AST traversal and matcher helpers for `TailRecMatch`.
module Pypurs.CodeGen.Convert.TailRecMatch.Support
  ( peelTco
  , unwrapDefer
  , flattenAnyCall
  , matchSingleArgCall
  , peelLocalAlias
  , sameStepFn
  , isLocalTco
  , isQualified
  , isCtor1
  , isCtorTag
  , isCtorField0
  , isFailTco
  , isBoolLit
  , countTcoLevel
  , onlyLoopField0
  , replaceLoopField0
  ) where

import Prelude

import Data.Array as Array
import Data.Array.NonEmpty as NEA
import Data.Foldable (foldl)
import Data.Maybe (Maybe(..))
import Data.Tuple (Tuple(..))
import PureScript.Backend.Optimizer.Codegen.Tco (TcoExpr(..))
import PureScript.Backend.Optimizer.CoreFn (Ident(..), Literal(..), ModuleName(..), Qualified(..))
import PureScript.Backend.Optimizer.Syntax
  ( BackendAccessor(..)
  , BackendOperator(..)
  , BackendOperator1(..)
  , BackendSyntax(..)
  , Level
  )

peelTco :: TcoExpr -> BackendSyntax TcoExpr
peelTco = case _ of
  TcoExpr _ (Typed _ inner) -> peelTco inner
  TcoExpr _ (TypeApp inner _) -> peelTco inner
  TcoExpr _ syn -> syn

unwrapDefer :: TcoExpr -> TcoExpr
unwrapDefer expr = case peelTco expr of
  EffectDefer inner -> inner
  _ -> expr

flattenAnyCall :: TcoExpr -> Tuple TcoExpr (Array TcoExpr)
flattenAnyCall expr = case peelTco expr of
  App fn args ->
    let
      Tuple head prev = flattenAnyCall fn
    in
      Tuple head (prev <> NEA.toArray args)
  UncurriedApp fn args ->
    let
      Tuple head prev = flattenAnyCall fn
    in
      Tuple head (prev <> args)
  UncurriedEffectApp fn args ->
    let
      Tuple head prev = flattenAnyCall fn
    in
      Tuple head (prev <> args)
  _ -> Tuple expr []

matchSingleArgCall :: TcoExpr -> Maybe (Tuple TcoExpr TcoExpr)
matchSingleArgCall expr = case flattenAnyCall expr of
  Tuple fn [ arg ] -> Just (Tuple fn arg)
  _ -> Nothing

peelLocalAlias :: Level -> TcoExpr -> Tuple Level TcoExpr
peelLocalAlias lvl expr = case peelTco expr of
  Let _ aliasLvl val inner | isLocalTco lvl val -> peelLocalAlias aliasLvl inner
  _ -> Tuple lvl expr

sameStepFn :: TcoExpr -> TcoExpr -> Boolean
sameStepFn a b = case peelTco a, peelTco b of
  Local _ l1, Local _ l2 -> l1 == l2
  Var q1, Var q2 -> q1 == q2
  _, _ -> false

isLocalTco :: Level -> TcoExpr -> Boolean
isLocalTco target expr = case peelTco expr of
  Local _ l -> l == target
  _ -> false

isQualified :: String -> String -> TcoExpr -> Boolean
isQualified modName ident expr = case peelTco expr of
  Var (Qualified (Just (ModuleName m)) (Ident n)) -> m == modName && n == ident
  _ -> false

isCtor1 :: String -> String -> TcoExpr -> Maybe TcoExpr
isCtor1 modName ctorName expr = case peelTco expr of
  CtorSaturated (Qualified (Just (ModuleName m)) (Ident n)) _ _ _ [ Tuple _ v ]
    | m == modName && n == ctorName -> Just v
  _ -> case flattenAnyCall expr of
    Tuple head [ v ] | isQualified modName ctorName head -> Just v
    _ -> Nothing

isCtorTag :: String -> String -> Level -> TcoExpr -> Boolean
isCtorTag modName ctorName targetLvl expr = case peelTco expr of
  PrimOp (Op1 (OpIsTag (Qualified (Just (ModuleName m)) (Ident n))) arg) ->
    m == modName && n == ctorName && isLocalTco targetLvl arg
  _ -> false

isCtorField0 :: String -> String -> Level -> TcoExpr -> Boolean
isCtorField0 modName ctorName targetLvl expr = case peelTco expr of
  Accessor arg (GetCtorField (Qualified (Just (ModuleName m)) (Ident n)) _ _ _ _ 0) ->
    m == modName && n == ctorName && isLocalTco targetLvl arg
  _ -> false

isFailTco :: TcoExpr -> Boolean
isFailTco expr = case peelTco expr of
  Fail _ -> true
  _ -> false

isBoolLit :: Boolean -> TcoExpr -> Boolean
isBoolLit expected expr = case peelTco expr of
  Lit (LitBoolean b) -> b == expected
  _ -> false

countTcoLevel :: Level -> TcoExpr -> Int
countTcoLevel target (TcoExpr _ syntax) = case syntax of
  Local _ l -> if l == target then 1 else 0
  Let _ l val body ->
    countTcoLevel target val + (if l == target then 0 else countTcoLevel target body)
  EffectBind _ l val body ->
    countTcoLevel target val + (if l == target then 0 else countTcoLevel target body)
  Abs params body ->
    if Array.any (\(Tuple _ l) -> l == target) (NEA.toArray params) then 0
    else countTcoLevel target body
  UncurriedAbs params body ->
    if Array.any (\(Tuple _ l) -> l == target) params then 0 else countTcoLevel target body
  UncurriedEffectAbs params body ->
    if Array.any (\(Tuple _ l) -> l == target) params then 0 else countTcoLevel target body
  LetRec l binds body ->
    if l == target then 0
    else foldl (\acc (Tuple _ v) -> acc + countTcoLevel target v) 0 (NEA.toArray binds)
      + countTcoLevel target body
  other -> foldl (\acc child -> acc + countTcoLevel target child) 0 other

onlyLoopField0 :: Level -> TcoExpr -> Boolean
onlyLoopField0 target expr@(TcoExpr _ syn) =
  if isCtorField0 "Control.Monad.Rec.Class" "Loop" target expr then true
  else case syn of
    Local _ l -> l /= target
    Let _ l val body -> onlyLoopField0 target val && (l == target || onlyLoopField0 target body)
    EffectBind _ l val body ->
      onlyLoopField0 target val && (l == target || onlyLoopField0 target body)
    Abs params body ->
      Array.any (\(Tuple _ l) -> l == target) (NEA.toArray params) || onlyLoopField0 target body
    UncurriedAbs params body ->
      Array.any (\(Tuple _ l) -> l == target) params || onlyLoopField0 target body
    UncurriedEffectAbs params body ->
      Array.any (\(Tuple _ l) -> l == target) params || onlyLoopField0 target body
    LetRec l binds body ->
      l == target
        ||
          ( Array.all (\(Tuple _ v) -> onlyLoopField0 target v) (NEA.toArray binds)
              && onlyLoopField0 target body
          )
    other -> foldl (\acc child -> acc && onlyLoopField0 target child) true other

replaceLoopField0 :: Level -> TcoExpr -> TcoExpr
replaceLoopField0 target expr@(TcoExpr ann syn) =
  if isCtorField0 "Control.Monad.Rec.Class" "Loop" target expr then
    TcoExpr ann (Local (Just (Ident "state")) target)
  else case syn of
    Let i l val body ->
      TcoExpr ann
        ( Let i l (replaceLoopField0 target val)
            (if l == target then body else replaceLoopField0 target body)
        )
    EffectBind i l val body ->
      TcoExpr ann
        ( EffectBind i l (replaceLoopField0 target val)
            (if l == target then body else replaceLoopField0 target body)
        )
    Abs params body ->
      if Array.any (\(Tuple _ l) -> l == target) (NEA.toArray params) then expr
      else TcoExpr ann (Abs params (replaceLoopField0 target body))
    UncurriedAbs params body ->
      if Array.any (\(Tuple _ l) -> l == target) params then expr
      else TcoExpr ann (UncurriedAbs params (replaceLoopField0 target body))
    UncurriedEffectAbs params body ->
      if Array.any (\(Tuple _ l) -> l == target) params then expr
      else TcoExpr ann (UncurriedEffectAbs params (replaceLoopField0 target body))
    LetRec l binds body ->
      if l == target then expr
      else
        TcoExpr ann
          ( LetRec l (map (\(Tuple id_ v) -> Tuple id_ (replaceLoopField0 target v)) binds)
              (replaceLoopField0 target body)
          )
    other -> TcoExpr ann (map (replaceLoopField0 target) other)
