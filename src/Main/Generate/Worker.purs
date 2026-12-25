-- | Per-module DAG-aware TAST optimization, codegen, PyPass, early-cutoff
-- | publishing, and emission worker.
module Main.Generate.Worker
  ( TranslatedFresh
  , earlierOwners
  , translateAndPublish
  , emitTranslated
  ) where

import Prelude

import Data.Array as Array
import Data.Map (Map)
import Data.Map as Map
import Data.Maybe (Maybe(..), isJust, maybe)
import Data.Newtype (unwrap)
import Data.Set as Set
import Data.Tuple (Tuple(..))
import Effect (Effect)
import Main.Generate.Emit (GenerateConfig, ModuleOutcome, emitModulePy, foreignOutputSha)
import Pypurs.Build.CacheBin as Bin
import Pypurs.Build.CacheWire
  ( EncodedImplSection
  , ReadArity
  , ReadImpl
  , ReadOwnerHash
  , ctorsToRecords
  , encodeAndHashImplSection
  , encodeFnConv
  , hashCtorRecords
  )
import Pypurs.Build.ModuleCache as ModuleCache
import Pypurs.Build.ModuleCache.Validate
  ( collectExternalOwners
  , collectExternalVars
  , collectReadDicts
  , collectSingleDictExternalVars
  )
import Pypurs.Build.Parallel as Parallel
import Pypurs.Build.Profile as Profile
import Pypurs.CodeGen.Convert
  ( CtorMetaMap
  , FnArityMap
  , codegenModule
  , defaultCodegenOptions
  , extractModuleCtors
  )
import Pypurs.CodeGen.Convert.Env (FnConv(..))
import Pypurs.Foreign.Scan (PyFfiFileInfo)
import Pypurs.PyAst (PyModule)
import Pypurs.PyPass.Pipeline as PyPass
import Pypurs.TastPass.Pipeline as TastPass
import Pypurs.TastPass.StaticSpec.Support (StaticDicts)
import PureScript.Backend.Optimizer.Convert (BackendModule)
import PureScript.Backend.Optimizer.CoreFn (Ident(..), ModuleName, Qualified(..))

type TranslatedFresh =
  { name :: String
  , backendMod :: BackendModule
  , pyMod :: PyModule
  , modCtors :: CtorMetaMap
  , arities :: FnArityMap
  , exportedDicts :: StaticDicts
  , mbForeignSrc :: Maybe String
  , encImpl :: Maybe EncodedImplSection
  , readDicts :: Array ReadImpl
  , readArities :: Array ReadArity
  , readCtors :: Array ReadOwnerHash
  }

earlierOwners :: Map String Int -> Int -> BackendModule -> Array String
earlierOwners indexByName curIdx backendMod =
  Array.filter
    (\o -> maybe false (_ < curIdx) (Map.lookup o indexByName))
    (Array.fromFoldable (collectExternalOwners backendMod.name backendMod))

translateAndPublish
  :: GenerateConfig
  -> Maybe ModuleCache.PreloadedBuild
  -> Bin.OwnerStore ModuleCache.OwnerExports
  -> Bin.OwnerStore (Parallel.Future ModuleOutcome)
  -> Map String Int
  -> Int
  -> Map ModuleName PyFfiFileInfo
  -> BackendModule
  -> Effect TranslatedFresh
translateAndPublish cfg mbPre ownerExports cgFutures indexByName curIdx ffiInfos backendMod = do
  let modName = backendMod.name
  let name = unwrap modName
  let extOwners = earlierOwners indexByName curIdx backendMod
  depInfo0 <- gatherOwnerExports ownerExports cgFutures extOwners
  tastInfo <- runTastIfRelease cfg ownerExports cgFutures indexByName curIdx depInfo0.arities
    backendMod
  let
    extSet = Set.fromFoldable extOwners
    postOwners = Array.filter (\o -> not (Set.member o extSet))
      (earlierOwners indexByName curIdx tastInfo.tastRes.module_)
  depExtra <- gatherOwnerExports ownerExports cgFutures postOwners
  let
    depInfo =
      { ctors: Map.union depExtra.ctors depInfo0.ctors
      , arities: Map.union depExtra.arities depInfo0.arities
      , readArities: depInfo0.readArities <> depExtra.readArities
      , readCtors: depInfo0.readCtors <> depExtra.readCtors
      }
  let mbFfiInfo = Map.lookup modName ffiInfos
  let mbForeignSrc = Map.lookup modName cfg.foreignMap
  let
    cgOpts = defaultCodegenOptions
      { devMode = cfg.options.devMode
      , privateNames = tastInfo.tastRes.privateNames
      }
  cgRes <- Profile.measurePure cfg.profile "translate" name \_ ->
    codegenModule cgOpts depInfo.ctors depInfo.arities mbFfiInfo tastInfo.tastRes.module_
  let pyMod = PyPass.runPyPasses cfg.options.devMode cgRes.pyModule
  let modCtors = extractModuleCtors tastInfo.tastRes.module_
  let ctorsHash = hashCtorRecords (ctorsToRecords modCtors)
  let exportedDicts = tastInfo.tastRes.exportedDicts
  pub <- publishTranslated mbPre ownerExports name backendMod modCtors ctorsHash cgRes.arities
    exportedDicts
    tastInfo.dictTargets
  pure
    { name
    , backendMod
    , pyMod
    , modCtors
    , arities: cgRes.arities
    , exportedDicts
    , mbForeignSrc
    , encImpl: pub.encImpl
    , readDicts: pub.readDicts
    , readArities: depInfo.readArities
    , readCtors: depInfo.readCtors
    }

publishTranslated
  :: Maybe ModuleCache.PreloadedBuild
  -> Bin.OwnerStore ModuleCache.OwnerExports
  -> String
  -> BackendModule
  -> CtorMetaMap
  -> String
  -> FnArityMap
  -> StaticDicts
  -> Array (Qualified Ident)
  -> Effect { encImpl :: Maybe EncodedImplSection, readDicts :: Array ReadImpl }
publishTranslated
  mbPre
  ownerExports
  name
  backendMod
  modCtors
  ctorsHash
  arities
  exportedDicts
  targets = do
  let hasDicts = not (Map.isEmpty exportedDicts)
  case mbPre of
    Just pre -> do
      enc <- encodeAndHashImplSection backendMod.implementations exportedDicts
      ModuleCache.publishOwner pre.live ownerExports name enc.implHashes enc.dictHashes modCtors
        ctorsHash
        arities
        hasDicts
        (pure exportedDicts)
      readDicts <- collectReadDicts pre.live targets
      pure { encImpl: Just enc, readDicts }
    Nothing -> do
      Bin.putOwner ownerExports name
        { ctors: modCtors
        , ctorsHash
        , arities
        , hasDicts
        , loadDicts: pure exportedDicts
        }
      pure { encImpl: Nothing, readDicts: [] }

runTastIfRelease
  :: GenerateConfig
  -> Bin.OwnerStore ModuleCache.OwnerExports
  -> Bin.OwnerStore (Parallel.Future ModuleOutcome)
  -> Map String Int
  -> Int
  -> FnArityMap
  -> BackendModule
  -> Effect { tastRes :: TastPass.PipelineResult, dictTargets :: Array (Qualified Ident) }
runTastIfRelease cfg ownerExports cgFutures indexByName curIdx depArities backendMod
  | cfg.options.devMode =
      pure
        { tastRes:
            { module_: backendMod
            , privateNames: Set.empty
            , exportedDicts: Map.empty
            }
        , dictTargets: []
        }
  | otherwise = do
      let modName = backendMod.name
      let initVars = Set.toUnfoldable (collectExternalVars modName backendMod)
      { dicts, dictTargets } <- collectCrossDicts ownerExports cgFutures indexByName curIdx modName
        initVars
      let pureArities = extractPureArities depArities
      tastRes <- Profile.measurePure cfg.profile "tast" (unwrap modName) \_ ->
        TastPass.optimizeModule cfg.pureFfiRules pureArities dicts backendMod
      pure { tastRes, dictTargets }

extractPureArities :: FnArityMap -> Map (Qualified Ident) Int
extractPureArities =
  Map.mapMaybe case _ of
    FnPureUncurried n -> Just n
    FnEffectDirect _ -> Nothing

collectCrossDicts
  :: Bin.OwnerStore ModuleCache.OwnerExports
  -> Bin.OwnerStore (Parallel.Future ModuleOutcome)
  -> Map String Int
  -> Int
  -> ModuleName
  -> Array (Qualified Ident)
  -> Effect { dicts :: StaticDicts, dictTargets :: Array (Qualified Ident) }
collectCrossDicts store cgFutures indexByName curIdx ownMod initQueue =
  go initQueue Set.empty Map.empty Map.empty
  where
  isEarlier o = maybe false (_ < curIdx) (Map.lookup o indexByName)
  awaitOwner owner = Bin.getOwner store owner >>= case _ of
    Just ex -> pure (Just ex)
    Nothing -> Bin.getOwner cgFutures owner >>= case _ of
      Nothing -> pure Nothing
      Just fut -> do
        _ <- Parallel.awaitFuture fut
        Bin.getOwner store owner
  loadOwnerDicts owner loaded = case Map.lookup owner loaded of
    Just ds -> pure (Tuple ds loaded)
    Nothing -> do
      mbEx <- awaitOwner owner
      ds <- case mbEx of
        Just ex | ex.hasDicts -> ex.loadDicts
        _ -> pure Map.empty
      pure (Tuple ds (Map.insert owner ds loaded))
  go queue visited loaded reachable = case Array.uncons queue of
    Nothing -> pure { dicts: reachable, dictTargets: Set.toUnfoldable visited }
    Just { head: q@(Qualified mbMod _), tail } -> case mbMod of
      Just mn | mn /= ownMod && isEarlier (unwrap mn) && not (Set.member q visited) -> do
        let owner = unwrap mn
        let visited' = Set.insert q visited
        Tuple ownerDicts loaded' <- loadOwnerDicts owner loaded
        case Map.lookup q ownerDicts of
          Nothing -> go tail visited' loaded' reachable
          Just dict ->
            let
              extra = Set.toUnfoldable (collectSingleDictExternalVars ownMod dict)
            in
              go (tail <> extra) visited' loaded' (Map.insert q dict reachable)
      _ -> go tail visited loaded reachable

emitTranslated
  :: GenerateConfig
  -> Maybe { session :: ModuleCache.CacheSession, preloaded :: ModuleCache.PreloadedBuild }
  -> Boolean
  -> Boolean
  -> TranslatedFresh
  -> Effect ModuleOutcome
emitTranslated cfg mbCache emitModular emitBundle tr = do
  emitted <- emitModulePy cfg mbCache emitModular emitBundle tr.pyMod tr.mbForeignSrc
  pure
    { name: tr.name
    , runtimeHelpers: tr.pyMod.runtimeHelpers
    , bundleBlock: emitted.bundleBlock
    , freshSave:
        if isJust mbCache then Just
          { name: tr.name
          , backend: tr.backendMod
          , ctors: tr.modCtors
          , arities: tr.arities
          , exportedDicts: tr.exportedDicts
          , runtimeHelpers: Array.fromFoldable tr.pyMod.runtimeHelpers
          , hasForeign: isJust tr.mbForeignSrc
          , foreignSha: maybe "" foreignOutputSha tr.mbForeignSrc
          , modularPy: emitted.modularPy
          , modularSha: emitted.modularSha
          , bundleBlock: emitted.bundleBlock
          , encodedImpl: tr.encImpl
          , reads: Nothing
          , readDicts: tr.readDicts
          , readArities: tr.readArities
          , readCtors: tr.readCtors
          }
        else Nothing
    }

gatherOwnerExports
  :: Bin.OwnerStore ModuleCache.OwnerExports
  -> Bin.OwnerStore (Parallel.Future ModuleOutcome)
  -> Array String
  -> Effect
       { ctors :: CtorMetaMap
       , arities :: FnArityMap
       , readArities :: Array ReadArity
       , readCtors :: Array ReadOwnerHash
       }
gatherOwnerExports store cgFutures owners = go 0 Map.empty Map.empty [] []
  where
  n = Array.length owners
  awaitOwner owner = Bin.getOwner store owner >>= case _ of
    Just ex -> pure (Just ex)
    Nothing -> Bin.getOwner cgFutures owner >>= case _ of
      Nothing -> pure Nothing
      Just fut -> do
        _ <- Parallel.awaitFuture fut
        Bin.getOwner store owner
  go i ctors arities rAr rCt
    | i >= n = pure { ctors, arities, readArities: rAr, readCtors: rCt }
    | otherwise = case Array.index owners i of
        Nothing -> pure { ctors, arities, readArities: rAr, readCtors: rCt }
        Just owner -> awaitOwner owner >>= case _ of
          Nothing -> go (i + 1) ctors arities rAr rCt
          Just ex ->
            let
              arList = map
                ( \(Tuple (Qualified _ (Ident k)) conv) ->
                    { owner, key: k, expected: Just (encodeFnConv conv) }
                )
                (Map.toUnfoldable ex.arities :: Array _)
              ctRec = { owner, expectedHash: ex.ctorsHash }
            in
              go (i + 1) (Map.union ex.ctors ctors) (Map.union ex.arities arities) (rAr <> arList)
                (Array.snoc rCt ctRec)
