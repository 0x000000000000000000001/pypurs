-- | Whole-program Release declaration reachability and export-demand pruning
-- | for `pypurs`, powered by the target-independent `Purlog.Demand` solver.
-- |
-- | Runs only in `--release` with an explicit `--main <Module>` (never in `--dev`).
module Pypurs.Analysis.PurlogDemand
  ( DemandApplication
  , applyDemand
  , computePyDemand
  , demandHashForModule
  , extractModuleFacts
  , formatDemandStats
  , isModuleReachable
  , pruneModuleWithDemand
  ) where

import Prelude

import Data.Array as Array
import Data.Foldable (foldl)
import Data.List (List)
import Data.List as List
import Data.Map (Map)
import Data.Map as Map
import Data.Maybe (Maybe(..), fromMaybe)
import Data.Newtype (unwrap)
import Data.Set (Set)
import Data.Set as Set
import Data.String as String
import Data.Tuple (Tuple(..))
import Pypurs.Analysis.PurlogDemand.FfiScan (scanPyFfiTargets)
import Pypurs.Hash (sha256Hex)
import Pypurs.PyAst.Names (mangleForeignModuleName, mangleModuleName)
import PureScript.Backend.Optimizer.CoreFn
  ( Ann
  , Bind(..)
  , Binder(..)
  , Binding(..)
  , CaseAlternative(..)
  , CaseGuard(..)
  , Expr(..)
  , Guard(..)
  , Ident(..)
  , Module(..)
  , ModuleName(..)
  , Prop(..)
  , Qualified(..)
  , ReExport(..)
  , importName
  )
import Purlog.Demand
  ( DeclRef
  , DemandResult
  , ModuleFacts
  , defaultPolicy
  , emptyDemand
  , solveDemand
  )

type DemandApplication =
  { demand :: DemandResult
  , modules :: List (Module Ann)
  , foreignMap :: Map ModuleName String
  , digests :: Map String String
  }

-- | Minimal core modules whose values/constructors may be synthesized directly
-- | by `pypurs` codegen, TAST passes, or PBO when the module becomes reachable.
intrinsicWholeOnReachMods :: Set String
intrinsicWholeOnReachMods = Set.fromFoldable
  [ "Data.Boolean"
  , "Data.Ordering"
  , "Data.Unit"
  ]

conditionalStdlibHelpers :: Map String (Array String)
conditionalStdlibHelpers = Map.fromFoldable
  [ Tuple "Data.Enum" [ "charToEnum", "fromEnum", "toEnum", "enumFromTo", "enumInt", "toCharCode" ]
  , Tuple "Data.Show" [ "showIntImpl", "showStringImpl", "showCharImpl", "showNumberImpl" ]
  ]

extractModuleFacts :: Module Ann -> ModuleFacts
extractModuleFacts (Module m) =
  let
    selfMod = unwrap m.name
    declRefs = foldl (addBind selfMod) Map.empty m.decls
    foreignNames = map unwrap (Array.fromFoldable (Map.keys m.foreign))
  in
    { name: selfMod
    , exports: map unwrap m.exports
    , foreignNames
    , declRefs
    }

addBind :: String -> Map String (Array DeclRef) -> Bind Ann -> Map String (Array DeclRef)
addBind selfMod acc = case _ of
  NonRec (Binding _ (Ident nm) expr) ->
    Map.insert nm (Array.fromFoldable (collectExprRefs selfMod Set.empty expr)) acc
  Rec bs ->
    foldl
      ( \m (Binding _ (Ident nm) expr) ->
          Map.insert nm (Array.fromFoldable (collectExprRefs selfMod Set.empty expr)) m
      )
      acc
      bs

collectExprRefs :: String -> Set String -> Expr Ann -> Set DeclRef
collectExprRefs selfMod locals = go locals
  where
  go loc = case _ of
    ExprVar _ (Qualified (Just (ModuleName mn)) (Ident id_)) ->
      Set.singleton { mod: mn, ident: id_ }
    ExprVar _ (Qualified Nothing (Ident id_)) ->
      if Set.member id_ loc then Set.empty
      else Set.singleton { mod: selfMod, ident: id_ }
    ExprLit _ lit ->
      foldl (\acc e -> Set.union acc (go loc e)) Set.empty lit
    ExprConstructor _ _ _ _ -> Set.empty
    ExprAccessor _ e _ -> go loc e
    ExprUpdate _ e ps ->
      foldl (\acc (Prop _ v) -> Set.union acc (go loc v)) (go loc e) ps
    ExprAbs _ (Ident p) body -> go (Set.insert p loc) body
    ExprTypeApp _ e _ -> go loc e
    ExprApp _ f x -> Set.union (go loc f) (go loc x)
    ExprLet _ binds body ->
      let
        st = foldl stepLetBind { loc, refs: Set.empty } binds
      in
        Set.union st.refs (go st.loc body)
    ExprCase _ scs alts ->
      let
        scRefs = foldl (\acc s -> Set.union acc (go loc s)) Set.empty scs
      in
        foldl (collectAlt loc) scRefs alts

  stepLetBind st = case _ of
    NonRec (Binding _ (Ident nm) e) ->
      { loc: Set.insert nm st.loc, refs: Set.union st.refs (go st.loc e) }
    Rec bs ->
      let
        loc' = foldl (\s (Binding _ (Ident nm) _) -> Set.insert nm s) st.loc bs
        refs' = foldl (\a (Binding _ _ e) -> Set.union a (go loc' e)) st.refs bs
      in
        { loc: loc', refs: refs' }

  collectAlt loc acc (CaseAlternative bs g) =
    let
      bRes = foldl (collectBinder selfMod) { loc, refs: Set.empty } bs
      gRefs = case g of
        Unconditional e -> go bRes.loc e
        Guarded gs ->
          foldl (\a (Guard c e) -> Set.union a (Set.union (go bRes.loc c) (go bRes.loc e)))
            Set.empty
            gs
    in
      Set.unions [ acc, bRes.refs, gRefs ]

collectBinder
  :: String
  -> { loc :: Set String, refs :: Set DeclRef }
  -> Binder Ann
  -> { loc :: Set String, refs :: Set DeclRef }
collectBinder selfMod st = case _ of
  BinderNull _ -> st
  BinderVar _ (Ident nm) -> st { loc = Set.insert nm st.loc }
  BinderNamed _ (Ident nm) b -> collectBinder selfMod (st { loc = Set.insert nm st.loc }) b
  BinderLit _ lit -> foldl (collectBinder selfMod) st lit
  BinderConstructor _ (Qualified mbMod _) (Qualified mbCtorMod (Ident ctorId)) bs ->
    let
      effMod = case mbCtorMod of
        Just m -> Just m
        Nothing -> mbMod
      refs' = case effMod of
        Just (ModuleName mn) -> Set.insert { mod: mn, ident: ctorId } st.refs
        Nothing -> Set.insert { mod: selfMod, ident: ctorId } st.refs
    in
      foldl (collectBinder selfMod) (st { refs = refs' }) bs

computePyDemand
  :: Maybe String
  -> Array (Module Ann)
  -> Map String ModuleFacts
  -> Map ModuleName String
  -> DemandResult
computePyDemand mbMain mods precomputedFacts foreignMap = case mbMain of
  Nothing -> emptyDemand
  Just mainMod ->
    let
      facts = map
        ( \mod@(Module m) ->
            fromMaybe (extractModuleFacts mod) (Map.lookup (unwrap m.name) precomputedFacts)
        )
        mods
      knownMods = Set.fromFoldable (map _.name facts)
      modByMangled = foldl addMangled Map.empty facts
      ffiEntries = Map.toUnfoldable foreignMap :: Array (Tuple ModuleName String)
      policy = (defaultPolicy mainMod)
        { wholeOnReachMods = intrinsicWholeOnReachMods
        , modWholeTargets = scanPyFfiTargets modByMangled ffiEntries
        , modHelperRefs = buildConditionalHelpers facts <> buildSpecHelpers knownMods facts
        }
    in
      solveDemand policy facts
  where
  addMangled acc f =
    let
      mn = ModuleName f.name
    in
      Map.insert (mangleModuleName mn) f.name (Map.insert (mangleForeignModuleName mn) f.name acc)

buildConditionalHelpers
  :: Array ModuleFacts -> Array { fromMod :: String, target :: DeclRef }
buildConditionalHelpers = Array.concatMap \f ->
  case Map.lookup f.name conditionalStdlibHelpers of
    Nothing -> []
    Just hs -> Array.mapMaybe
      ( \h ->
          if Map.member h f.declRefs || Array.elem h f.foreignNames then
            Just { fromMod: f.name, target: { mod: f.name, ident: h } }
          else Nothing
      )
      hs

buildSpecHelpers
  :: Set String -> Array ModuleFacts -> Array { fromMod :: String, target :: DeclRef }
buildSpecHelpers knownMods facts =
  if Set.member "Test.Spec.Discovery" knownMods then
    Array.mapMaybe
      ( \f ->
          if f.name /= "Test.Spec.Discovery" && Array.elem "spec" f.exports then
            Just { fromMod: "Test.Spec.Discovery", target: { mod: f.name, ident: "spec" } }
          else Nothing
      )
      facts
  else []

demandHashForModule :: DemandResult -> String -> String
demandHashForModule demand modName =
  if not demand.enabled then ""
  else if Set.member modName demand.wholeReachableMods then ":pl:WHOLE"
  else
    let
      live = Array.sort
        (Array.fromFoldable (fromMaybe Set.empty (Map.lookup modName demand.reachableDeclsByMod)))
      ext = Array.sort
        (Array.fromFoldable (fromMaybe Set.empty (Map.lookup modName demand.extDemandedByMod)))
    in
      if Array.null live && Array.null ext then ":pl:EMPTY"
      else ":pl:" <> sha256Hex (String.joinWith "," live <> "\x00" <> String.joinWith "," ext)

formatDemandStats :: DemandResult -> String
formatDemandStats demand =
  let
    st = demand.stats
  in
    "[pypurs] purlog demand: live=" <> show st.liveDecls <> "/" <> show st.totalDecls
      <> " dead="
      <> show st.deadDecls
      <> " ext="
      <> show st.liveExtDemanded
      <> " wholeMods="
      <> show st.wholeMods

isModuleNameReachable :: DemandResult -> String -> Boolean
isModuleNameReachable demand dotted =
  if not demand.enabled then true
  else Set.member dotted demand.wholeReachableMods || Map.member dotted demand.reachableDeclsByMod

isModuleReachable :: DemandResult -> Module Ann -> Boolean
isModuleReachable demand (Module m) = isModuleNameReachable demand (unwrap m.name)

isCtorExpr :: Expr Ann -> Boolean
isCtorExpr = case _ of
  ExprConstructor _ _ _ _ -> true
  ExprTypeApp _ inner _ -> isCtorExpr inner
  _ -> false

keepReExport :: DemandResult -> ReExport -> Boolean
keepReExport demand (ReExport (ModuleName reMod) (Ident reId)) =
  Set.member reMod demand.wholeReachableMods
    || Set.member reId (fromMaybe Set.empty (Map.lookup reMod demand.extDemandedByMod))

pruneModuleWithDemand :: DemandResult -> Module Ann -> Module Ann
pruneModuleWithDemand demand mod@(Module m) =
  if not demand.enabled then mod
  else
    let
      dotted = unwrap m.name
      prunedImports =
        Array.filter (\imp -> isModuleNameReachable demand (unwrap (importName imp))) m.imports
    in
      if Set.member dotted demand.wholeReachableMods then
        Module
          ( m
              { imports = prunedImports
              , reExports = Array.filter (keepReExport demand) m.reExports
              }
          )
      else
        let
          liveSet = fromMaybe Set.empty (Map.lookup dotted demand.reachableDeclsByMod)
          extSet = fromMaybe Set.empty (Map.lookup dotted demand.extDemandedByMod)
          ctorNames = foldl collectCtors Set.empty m.decls
          keepBinding (Binding _ (Ident nm) e) = Set.member nm liveSet || isCtorExpr e
          prunedDecls = Array.mapMaybe (pruneBind keepBinding) m.decls
          prunedExports = Array.filter
            ( \id_@(Ident nm) ->
                Set.member nm extSet || Map.member id_ m.foreign || Set.member nm ctorNames
            )
            m.exports
        in
          Module
            ( m
                { imports = prunedImports
                , reExports = []
                , decls = prunedDecls
                , exports = prunedExports
                }
            )
  where
  collectCtors acc = case _ of
    NonRec (Binding _ (Ident nm) e) -> if isCtorExpr e then Set.insert nm acc else acc
    Rec bs ->
      foldl (\a (Binding _ (Ident nm) e) -> if isCtorExpr e then Set.insert nm a else a) acc bs
  pruneBind keep = case _ of
    NonRec b -> if keep b then Just (NonRec b) else Nothing
    Rec bs ->
      let
        kept = Array.filter keep bs
      in
        if Array.null kept then Nothing else Just (Rec kept)

-- | Compute `Purlog.Demand` when active, filter/prune modules, narrow FFI map,
-- | and fold deterministic demand hashes into per-module build cache digests.
applyDemand
  :: Boolean
  -> Maybe String
  -> List (Module Ann)
  -> Map String ModuleFacts
  -> Map ModuleName String
  -> Map String String
  -> DemandApplication
applyDemand usePurlog mbMain modules demandFacts foreignMap digests =
  if not usePurlog then
    { demand: emptyDemand, modules, foreignMap, digests }
  else
    let
      demand = computePyDemand mbMain (Array.fromFoldable modules) demandFacts foreignMap
    in
      if not demand.enabled then
        { demand, modules, foreignMap, digests }
      else
        let
          prunedArr = Array.mapMaybe
            ( \m ->
                if isModuleReachable demand m then Just (pruneModuleWithDemand demand m)
                else Nothing
            )
            (Array.fromFoldable modules)
          keptNames = Set.fromFoldable (map (\(Module m) -> m.name) prunedArr)
          activeForeign = Map.filterKeys (\k -> Set.member k keptNames) foreignMap
          activeDigests = foldl (foldDigest demand) digests prunedArr
        in
          { demand
          , modules: List.fromFoldable prunedArr
          , foreignMap: activeForeign
          , digests: activeDigests
          }
  where
  foldDigest demand acc (Module m) =
    let
      name = unwrap m.name
      baseTag = demandHashForModule demand name
      reTag =
        if Array.null m.reExports then ""
        else
          let
            rendered = Array.sort $
              map (\(ReExport (ModuleName rm) (Ident ri)) -> rm <> "." <> ri) m.reExports
          in
            ":re:" <> sha256Hex (String.joinWith "," rendered)
    in
      case Map.lookup name acc of
        Just raw | raw /= "" -> Map.insert name (raw <> baseTag <> reTag) acc
        _ -> acc
