-- | Early-cutoff candidate validation and dependency analysis for ModuleCache v2.
module Pypurs.Build.ModuleCache.Validate
  ( validateMetaReads
  , awaitUnavailable
  , collectReadImpls
  , collectReadDicts
  , collectReadDirectives
  , collectExternalOwners
  , collectExternalVars
  , collectSingleDictExternalVars
  , ctorOwnerKey
  , dictOwnerKey
  , pubOwnerKey
  ) where

import Prelude

import Data.Array as Array
import Data.Foldable (all, foldM, foldl, for_)
import Data.Map (Map)
import Data.Map as Map
import Data.Maybe (Maybe(..), fromMaybe, isJust, isNothing)
import Data.Newtype (unwrap)
import Data.Set (Set)
import Data.Set as Set
import Data.Tuple (Tuple(..))
import Effect (Effect)
import Effect.Ref as Ref
import Pypurs.Build.CacheBin as Bin
import Pypurs.Build.CacheWire (CachedMeta, ReadDirective, ReadImpl)
import Pypurs.TastPass.StaticSpec.Support (StaticDict)
import PureScript.Backend.Optimizer.Convert (BackendModule)
import PureScript.Backend.Optimizer.CoreFn
  ( Ident(..)
  , ModuleName(..)
  , Prop(..)
  , Qualified(..)
  , ReExport(..)
  )
import PureScript.Backend.Optimizer.Observation as Observation
import PureScript.Backend.Optimizer.Semantics (NeutralExpr(..))
import PureScript.Backend.Optimizer.Syntax
  ( BackendAccessor(..)
  , BackendOperator(..)
  , BackendOperator1(..)
  , BackendSyntax(..)
  )

ctorOwnerKey :: String -> String
ctorOwnerKey owner = "$ctor:" <> owner

dictOwnerKey :: String -> String
dictOwnerKey owner = "$dict:" <> owner

pubOwnerKey :: String -> String
pubOwnerKey owner = "$pub:" <> owner

-- | Signal PBO's parallel scheduler about any earlier upstream owners still in flight.
awaitUnavailable :: Observation.View -> Array String -> Effect Unit
awaitUnavailable view owners = do
  touchRef <- Ref.new 0
  for_ owners \owner ->
    unless (view.availableOwner owner) do
      let found = isJust (view.directive (Qualified (Just (ModuleName owner)) (Ident "")))
      Ref.modify_ (\c -> c + if found then 1 else 2) touchRef

-- | Validate that all cross-module observations recorded in `meta` still hold
-- | against `live` state and PBO's `Observation.View`.
validateMetaReads
  :: Bin.LiveState -> Observation.View -> (String -> Boolean) -> CachedMeta -> Effect Boolean
validateMetaReads live view isEarlier meta = do
  implsOk <- foldM checkImpl true meta.readImpls
  if not implsOk || not (all checkDir meta.readDirectives) then pure false
  else do
    dictsOk <- foldM checkDict true meta.readDicts
    if not dictsOk then pure false
    else do
      aritiesOk <- foldM checkArity true meta.readArities
      if not aritiesOk then pure false
      else foldM checkCtor true meta.readCtors
  where
  checkImpl false _ = pure false
  checkImpl true ri
    | isEarlier ri.owner = (_ == ri.expectedHash) <$> Bin.lookupImplHash live ri.owner ri.ident
    | otherwise = pure (ri.expectedHash == "")
  checkDict false _ = pure false
  checkDict true rd
    | isEarlier rd.owner =
        (_ == rd.expectedHash) <$> Bin.lookupImplHash live (dictOwnerKey rd.owner) rd.ident
    | otherwise = pure (rd.expectedHash == "")
  checkDir rd =
    view.directive (Qualified (Just (ModuleName rd.owner)) (Ident rd.ident)) == rd.expected
  checkArity false _ = pure false
  checkArity true ra
    | isEarlier ra.owner =
        Bin.checkOwnerArity live ra.owner ra.key (isJust ra.expected) (fromMaybe 0 ra.expected)
    | otherwise = pure (isNothing ra.expected)
  checkCtor false _ = pure false
  checkCtor true rc
    | isEarlier rc.owner =
        (_ == rc.expectedHash) <$> Bin.lookupImplHash live (ctorOwnerKey rc.owner) ""
    | otherwise = pure (rc.expectedHash == "")

collectReadDicts :: Bin.LiveState -> Array (Qualified Ident) -> Effect (Array ReadImpl)
collectReadDicts live targets = go targets []
  where
  go remaining acc = case Array.uncons remaining of
    Nothing -> pure acc
    Just { head: Qualified mbMod (Ident ident), tail } -> case mbMod of
      Nothing -> go tail acc
      Just (ModuleName owner) -> do
        h <- Bin.lookupImplHash live (dictOwnerKey owner) ident
        go tail (Array.snoc acc { owner, ident, expectedHash: h })

-- | Snapshot hashes for all cross-module implementations read during PBO optimization.
collectReadImpls
  :: Bin.LiveState -> Map (Qualified Ident) Boolean -> Effect (Maybe (Array ReadImpl))
collectReadImpls live implMap = go (Map.toUnfoldable implMap :: Array _) []
  where
  go remaining acc = case Array.uncons remaining of
    Nothing -> pure (Just acc)
    Just { head: Tuple (Qualified mbMod (Ident ident)) existed, tail } -> case mbMod of
      Nothing -> go tail acc
      Just (ModuleName owner) -> do
        h <- Bin.lookupImplHash live owner ident
        if existed && h == "" then pure Nothing
        else go tail (Array.snoc acc { owner, ident, expectedHash: if existed then h else "" })

-- | Convert PBO's observed directive reads into serializable cache records.
collectReadDirectives :: Maybe Observation.Reads -> Array ReadDirective
collectReadDirectives = case _ of
  Nothing -> []
  Just reads -> Array.mapMaybe toRec (Map.toUnfoldable reads.directives :: Array _)
  where
  toRec (Tuple (Qualified mbMod (Ident ident)) expected) =
    map (\(ModuleName owner) -> { owner, ident, expected }) mbMod

-- | Collect external module names referenced by a `BackendModule`'s bindings and re-exports.
collectExternalOwners :: ModuleName -> BackendModule -> Set String
collectExternalOwners selfMod mod =
  let
    fromBindings = foldl
      (\s grp -> foldl (\s2 (Tuple _ ex) -> collectExpr s2 ex) s grp.bindings)
      Set.empty
      mod.bindings
    fromReExports = foldl (\s (ReExport mn _) -> Set.insert (unwrap mn) s) fromBindings
      (Array.fromFoldable mod.reExports)
  in
    Set.delete (unwrap selfMod) fromReExports
  where
  addQual s = case _ of
    Qualified (Just mn) _ -> Set.insert (unwrap mn) s
    _ -> s
  collectExpr s (NeutralExpr syn) = case syn of
    Var qi -> addQual s qi
    CtorSaturated qi _ _ _ fields ->
      foldl (\a (Tuple _ e) -> collectExpr a e) (addQual s qi) fields
    Accessor target (GetCtorField qi _ _ _ _ _) ->
      collectExpr (addQual s qi) target
    PrimOp (Op1 (OpIsTag qi) target) ->
      collectExpr (addQual s qi) target
    other -> foldl collectExpr s other

collectExternalVars :: ModuleName -> BackendModule -> Set (Qualified Ident)
collectExternalVars selfMod mod =
  foldl (\s grp -> foldl (\s2 (Tuple _ ex) -> collectVarsInExpr selfMod s2 ex) s grp.bindings)
    Set.empty
    mod.bindings

collectSingleDictExternalVars :: ModuleName -> StaticDict -> Set (Qualified Ident)
collectSingleDictExternalVars selfMod dict =
  let
    s1 = foldl (\s f -> collectVarsInExpr selfMod s f.value) Set.empty dict.frames
  in
    foldl (\s (Prop _ e) -> collectVarsInExpr selfMod s e) s1 dict.props

collectVarsInExpr :: ModuleName -> Set (Qualified Ident) -> NeutralExpr -> Set (Qualified Ident)
collectVarsInExpr selfMod = go
  where
  go s (NeutralExpr syn) = case syn of
    Var qi@(Qualified (Just mn) _) | mn /= selfMod -> Set.insert qi s
    other -> foldl go s other
