-- | Parallel & incremental build driver backed by PBO's parallel builder
-- | and observation-driven modular disk cache v2 with early cutoff.
module Main.Generate
  ( generate
  ) where

import Prelude

import Data.Array as Array
import Data.Either (Either(..))
import Data.List (List(..))
import Data.Map (Map)
import Data.Map as Map
import Data.Maybe (Maybe(..), fromMaybe, isJust, maybe)
import Data.Newtype (unwrap)
import Data.Set as Set
import Data.String as String
import Data.String.Pattern (Pattern(..))
import Data.Tuple (Tuple(..))
import Effect (Effect)
import Effect.Aff (Aff, attempt, throwError)
import Effect.Class (liftEffect)
import Effect.Exception (error, message, throwException)
import Effect.Ref as Ref
import Main.Generate.Emit
  ( GenerateConfig
  , ModuleOutcome
  , emitModulePy
  , emitSharedOutputs
  , foreignOutputSha
  , makeBuildOptions
  , makeScheduler
  , restoreModularPy
  )
import Main.Options (EmissionMode(..), pypursVersion)
import Pypurs.Build.CacheBin as Bin
import Pypurs.Build.CacheWire
  ( ReadArity
  , ReadOwnerHash
  , ctorsToRecords
  , encodeAndHashImplSection
  , encodeFnConv
  , hashCtorRecords
  )
import Pypurs.Build.Metrics as Metrics
import Pypurs.Build.ModuleCache as ModuleCache
import Pypurs.Build.ModuleCache.Validate (collectExternalOwners)
import Pypurs.Build.Parallel as Parallel
import Pypurs.Build.Profile as Profile
import Pypurs.CodeGen.Convert
  ( CtorMetaMap
  , FnArityMap
  , codegenModule
  , defaultCodegenOptions
  , extractModuleCtors
  )
import Pypurs.Foreign.Scan (PyFfiFileInfo, scanPyFfi)
import Pypurs.PyPass.Pipeline as PyPass
import PureScript.Backend.Optimizer.Builder (buildModulesParallelWithBindingLookupAndProfile)
import PureScript.Backend.Optimizer.Convert (BackendModule)
import PureScript.Backend.Optimizer.CoreFn
  ( Ident(..)
  , Module(..)
  , ModuleName
  , Qualified(..)
  , importName
  )
import PureScript.Backend.Optimizer.Observation as Observation
import PureScript.Backend.Optimizer.Semantics (OptimizationProfile(..))

data PendingItem
  = PendingRestored ModuleCache.LoadedEntry
  | PendingFresh ModuleOutcome

generate :: GenerateConfig -> Aff Unit
generate cfg = do
  let
    opts = cfg.options
    emitModular = opts.emission /= EmitBundleOnly
    emitBundle = opts.emission /= EmitModular
    detailed = opts.verbose || opts.profileBuild
    ffiInfos = map scanPyFfi cfg.foreignMap
  Metrics.measureDetailed opts.quiet detailed "optimize + emit" \_ ->
    if opts.noCache || not cfg.cacheable then do
      matMods <- cfg.materializeAll cfg.modules
      generateUncached (cfg { modules = matMods }) ffiInfos emitModular emitBundle
    else do
      mbSession <- liftEffect $ prepareSession cfg emitModular emitBundle
      case mbSession of
        Just session -> do
          generateCached cfg session ffiInfos emitModular emitBundle
          when (not opts.quiet && detailed) $ liftEffect session.report
        Nothing -> do
          matMods <- cfg.materializeAll cfg.modules
          generateUncached (cfg { modules = matMods }) ffiInfos emitModular emitBundle

prepareSession :: GenerateConfig -> Boolean -> Boolean -> Effect (Maybe ModuleCache.CacheSession)
prepareSession cfg emitModular emitBundle = Profile.measureEffect cfg.profile "cache.plan" "" do
  let
    modArr = Array.fromFoldable cfg.modules
    indexByName = Map.fromFoldable $
      Array.mapWithIndex (\i (Module m) -> Tuple (unwrap m.name) i) modArr
    inputs = Array.mapWithIndex (toInput indexByName) modArr
  ModuleCache.prepareCacheSession
    { pypursVersion
    , outputDir: cfg.options.outputDir
    , emitModular
    , emitBundle
    , devMode: cfg.options.devMode
    , directivesHash: cfg.directivesHash
    , baseDirectives: cfg.directives
    }
    inputs
  where
  toInput indexByName i (Module m) =
    let
      name = unwrap m.name
      mbForeign = Map.lookup m.name cfg.foreignMap
      deps = Array.filter
        (\d -> d /= name && maybe false (_ < i) (Map.lookup d indexByName))
        (map (unwrap <<< importName) m.imports)
    in
      { name
      , coreFnDigest: fromMaybe "" (Map.lookup name cfg.digests)
      , foreignSha: maybe "" foreignOutputSha mbForeign
      , hasForeign: isJust mbForeign
      , dependencies: deps
      }

generateCached
  :: GenerateConfig
  -> ModuleCache.CacheSession
  -> Map ModuleName PyFfiFileInfo
  -> Boolean
  -> Boolean
  -> Aff Unit
generateCached cfg session ffiInfos emitModular emitBundle =
  go (Array.length session.orderedNames + 1)
  where
  go retriesLeft = do
    res <- attempt (runCachedAttempt cfg session ffiInfos emitModular emitBundle)
    case res of
      Right _ -> pure unit
      Left err
        | retriesLeft > 0
            && String.contains (Pattern ModuleCache.cacheCorruptMarker) (message err) ->
            go (retriesLeft - 1)
        | otherwise -> throwError err

runCachedAttempt
  :: GenerateConfig
  -> ModuleCache.CacheSession
  -> Map ModuleName PyFfiFileInfo
  -> Boolean
  -> Boolean
  -> Aff Unit
runCachedAttempt cfg session ffiInfos emitModular emitBundle = do
  let
    jobs = max 1 cfg.jobs
    optProfile = if cfg.options.devMode then Dev else Release
  preloaded <- liftEffect $
    Profile.measureEffect cfg.profile "cache.load" "" (ModuleCache.preloadBuild jobs session)
  pboPool <- liftEffect $ Parallel.newJobPool jobs
  pendingRef <- liftEffect $ Ref.new (Nil :: List PendingItem)
  readsRef <- liftEffect $ Ref.new (Map.empty :: Map String Observation.Reads)
  let
    scheduler = makeScheduler cfg pboPool
    observer =
      { onSkipModule: \buildEnv (Module m) view ->
          liftEffect $ ModuleCache.validateCandidate session preloaded buildEnv.moduleIndex m.name
            view
      , onReads: \_ (Module m) reads ->
          liftEffect $ Ref.modify_ (Map.insert (unwrap m.name) reads) readsRef
      }
    onReuse _ _ backendMod = liftEffect do
      let name = unwrap backendMod.name
      Profile.restoredModule cfg.profile name
      case Map.lookup name preloaded.loaded of
        Just entry -> Ref.modify_ (Cons (PendingRestored entry)) pendingRef
        Nothing -> throwException (error ("Missing module cache entry for " <> name))
    onCodegen _ _ backendMod _ = liftEffect do
      outcome <- translateFreshCached cfg session preloaded ffiInfos emitModular emitBundle
        backendMod
      Ref.modify_ (Cons (PendingFresh outcome)) pendingRef
  buildModulesParallelWithBindingLookupAndProfile optProfile Nothing preloaded.restoredHeaders
    preloaded.schedulingHints
    cfg.prepareFresh
    (Just (ModuleCache.loadCachedImpls session preloaded))
    (Just observer)
    onReuse
    { jobs, scheduler, onStats: Nothing }
    (makeBuildOptions cfg onCodegen)
    cfg.modules
  liftEffect $ finalizeCachedBuild cfg session preloaded emitModular emitBundle jobs pendingRef
    readsRef

translateFreshCached
  :: GenerateConfig
  -> ModuleCache.CacheSession
  -> ModuleCache.PreloadedBuild
  -> Map ModuleName PyFfiFileInfo
  -> Boolean
  -> Boolean
  -> BackendModule
  -> Effect ModuleOutcome
translateFreshCached cfg session preloaded ffiInfos emitModular emitBundle backendMod = do
  let modName = backendMod.name
  let name = unwrap modName
  let extOwners = Array.fromFoldable (collectExternalOwners modName backendMod)
  depInfo <- gatherOwnerExports preloaded.ownerExports extOwners
  let mbFfiInfo = Map.lookup modName ffiInfos
  let mbForeignSrc = Map.lookup modName cfg.foreignMap
  let cgOpts = defaultCodegenOptions { devMode = cfg.options.devMode }
  cgRes <- Profile.measurePure cfg.profile "translate" name \_ ->
    codegenModule cgOpts depInfo.ctors depInfo.arities mbFfiInfo backendMod
  let pyMod = PyPass.runPyPasses cfg.options.devMode cgRes.pyModule
  let modCtors = extractModuleCtors backendMod
  let ctorsHash = hashCtorRecords (ctorsToRecords modCtors)
  encImpl <- encodeAndHashImplSection backendMod.implementations
  ModuleCache.publishOwner preloaded.live preloaded.ownerExports name encImpl.implHashes modCtors
    ctorsHash
    cgRes.arities
  emitted <- emitModulePy cfg (Just { session, preloaded }) emitModular emitBundle pyMod
    mbForeignSrc
  pure
    { name
    , runtimeHelpers: pyMod.runtimeHelpers
    , bundleBlock: emitted.bundleBlock
    , freshSave: Just
        { name
        , backend: backendMod
        , ctors: modCtors
        , arities: cgRes.arities
        , runtimeHelpers: Array.fromFoldable pyMod.runtimeHelpers
        , hasForeign: isJust mbForeignSrc
        , foreignSha: maybe "" foreignOutputSha mbForeignSrc
        , modularPy: emitted.modularPy
        , modularSha: emitted.modularSha
        , bundleBlock: emitted.bundleBlock
        , encodedImpl: Just encImpl
        , reads: Nothing
        , readArities: depInfo.readArities
        , readCtors: depInfo.readCtors
        }
    }

gatherOwnerExports
  :: Bin.OwnerStore ModuleCache.OwnerExports
  -> Array String
  -> Effect
       { ctors :: CtorMetaMap
       , arities :: FnArityMap
       , readArities :: Array ReadArity
       , readCtors :: Array ReadOwnerHash
       }
gatherOwnerExports store owners = go 0 Map.empty Map.empty [] []
  where
  n = Array.length owners
  go i ctors arities rAr rCt
    | i >= n = pure { ctors, arities, readArities: rAr, readCtors: rCt }
    | otherwise = case Array.index owners i of
        Nothing -> pure { ctors, arities, readArities: rAr, readCtors: rCt }
        Just owner -> Bin.getOwner store owner >>= case _ of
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

finalizeCachedBuild
  :: GenerateConfig
  -> ModuleCache.CacheSession
  -> ModuleCache.PreloadedBuild
  -> Boolean
  -> Boolean
  -> Int
  -> Ref.Ref (List PendingItem)
  -> Ref.Ref (Map String Observation.Reads)
  -> Effect Unit
finalizeCachedBuild cfg session preloaded emitModular emitBundle jobs pendingRef readsRef = do
  pending <- Array.reverse <<< Array.fromFoldable <$> Ref.read pendingRef
  readsMap <- Ref.read readsRef
  outcomes <- Parallel.parMapEffect jobs
    (finalizeItem cfg session preloaded emitModular emitBundle readsMap)
    pending
  emitSharedOutputs cfg.profile cfg.options cfg.targetMains emitModular emitBundle outcomes
  let freshInputs = Array.mapMaybe _.freshSave outcomes
  let misses = Array.length freshInputs
  stores <- Profile.measureEffect cfg.profile "cache.store" "" do
    n <-
      if Array.null freshInputs then pure 0
      else ModuleCache.storeFreshModules jobs session preloaded freshInputs
    ModuleCache.flushCacheIndex session preloaded
    pure n
  session.recordSummary { hits: Array.length outcomes - misses, misses, stores }

finalizeItem
  :: GenerateConfig
  -> ModuleCache.CacheSession
  -> ModuleCache.PreloadedBuild
  -> Boolean
  -> Boolean
  -> Map String Observation.Reads
  -> PendingItem
  -> Effect ModuleOutcome
finalizeItem cfg session preloaded emitModular emitBundle readsMap = case _ of
  PendingRestored entry ->
    if emitModular && not emitBundle && entry.diskOk then
      pure
        { name: entry.name
        , runtimeHelpers: Set.fromFoldable entry.meta.runtimeHelpers
        , bundleBlock: Nothing
        , freshSave: Nothing
        }
    else do
      cachedPy <- ModuleCache.loadCachedPyOrFail session entry
      when emitModular $ restoreModularPy cfg session preloaded entry cachedPy
      when (emitBundle && not (isJust cachedPy.bundleBlock)) $
        throwException (error ("Incomplete cached bundle block for " <> entry.name))
      pure
        { name: entry.name
        , runtimeHelpers: Set.fromFoldable entry.meta.runtimeHelpers
        , bundleBlock: cachedPy.bundleBlock
        , freshSave: Nothing
        }
  PendingFresh outcome ->
    pure $ outcome
      { freshSave = map (\fs -> fs { reads = Map.lookup outcome.name readsMap }) outcome.freshSave }

generateUncached
  :: GenerateConfig -> Map ModuleName PyFfiFileInfo -> Boolean -> Boolean -> Aff Unit
generateUncached cfg ffiInfos emitModular emitBundle = do
  let jobs = max 1 cfg.jobs
  let optProfile = if cfg.options.devMode then Dev else Release
  pboPool <- liftEffect $ Parallel.newJobPool jobs
  ctorsRef <- liftEffect $ Ref.new (Map.empty :: CtorMetaMap)
  aritiesRef <- liftEffect $ Ref.new (Map.empty :: FnArityMap)
  outcomesRef <- liftEffect $ Ref.new (Nil :: List ModuleOutcome)
  let
    scheduler = makeScheduler cfg pboPool
    onCodegen _ _ backendMod _ = liftEffect do
      prevCtors <- Ref.read ctorsRef
      prevArities <- Ref.read aritiesRef
      let modName = backendMod.name
      let name = unwrap modName
      let mbFfiInfo = Map.lookup modName ffiInfos
      let mbForeignSrc = Map.lookup modName cfg.foreignMap
      let cgOpts = defaultCodegenOptions { devMode = cfg.options.devMode }
      cgRes <- Profile.measurePure cfg.profile "translate" name \_ ->
        codegenModule cgOpts prevCtors prevArities mbFfiInfo backendMod
      let pyMod = PyPass.runPyPasses cfg.options.devMode cgRes.pyModule
      Ref.write (Map.union (extractModuleCtors backendMod) prevCtors) ctorsRef
      Ref.write (Map.union cgRes.arities prevArities) aritiesRef
      emitted <- emitModulePy cfg Nothing emitModular emitBundle pyMod mbForeignSrc
      Ref.modify_
        ( Cons
            { name
            , runtimeHelpers: pyMod.runtimeHelpers
            , bundleBlock: emitted.bundleBlock
            , freshSave: Nothing
            }
        )
        outcomesRef
  buildModulesParallelWithBindingLookupAndProfile optProfile Nothing Map.empty Map.empty pure
    Nothing
    Nothing
    (\_ _ _ -> pure unit)
    { jobs, scheduler, onStats: Nothing }
    (makeBuildOptions cfg onCodegen)
    cfg.modules
  liftEffect do
    outcomes <- Array.reverse <<< Array.fromFoldable <$> Ref.read outcomesRef
    emitSharedOutputs cfg.profile cfg.options cfg.targetMains emitModular emitBundle outcomes
