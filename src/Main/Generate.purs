-- | Parallel & incremental build driver backed by PBO's parallel builder,
-- | a DAG-aware parallel codegen/emission pool, and observation-driven disk cache v2
-- | with eager early-cutoff publishing.
module Main.Generate
  ( generate
  ) where

import Prelude

import Data.Array as Array
import Data.Either (Either(..))
import Data.Foldable (foldM, foldl, for_)
import Data.List (List(..))
import Data.Map (Map)
import Data.Map as Map
import Data.Maybe (Maybe(..), fromMaybe, isJust, maybe)
import Data.Newtype (unwrap)
import Data.Set (Set)
import Data.Set as Set
import Data.String as String
import Data.String.Pattern (Pattern(..))
import Data.Tuple (Tuple(..))
import Effect (Effect)
import Effect.Aff (Aff, attempt, runAff_, throwError)
import Effect.Class (liftEffect)
import Effect.Exception (error, message, throwException)
import Effect.Ref as Ref
import Main.Generate.Emit
  ( GenerateConfig
  , ModuleOutcome
  , emitSharedOutputs
  , foreignOutputSha
  , makeBuildOptions
  , makeScheduler
  , restoreModularPy
  )
import Main.Generate.Worker (TranslatedFresh, earlierOwners, emitTranslated, translateAndPublish)
import Main.Options (EmissionMode(..), pypursVersion)
import Pypurs.Build.CacheBin as Bin
import Pypurs.Build.Metrics as Metrics
import Pypurs.Build.ModuleCache as ModuleCache
import Pypurs.Build.Parallel as Parallel
import Pypurs.Build.Profile as Profile
import Pypurs.Foreign.Scan (PyFfiFileInfo, scanPyFfi)
import PureScript.Backend.Optimizer.Builder
  ( JobScheduler
  , buildModulesParallelWithBindingLookupAndProfile
  )
import PureScript.Backend.Optimizer.Convert (BackendModule)
import PureScript.Backend.Optimizer.CoreFn (Module(..), ModuleName, importName)
import PureScript.Backend.Optimizer.Observation as Observation
import PureScript.Backend.Optimizer.Semantics (OptimizationProfile(..))

data PendingItem
  = PendingRestored ModuleCache.LoadedEntry
  | PendingFresh (Parallel.Future ModuleOutcome)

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
    , pureFfiHash: cfg.pureFfiHash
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
  let jobs = max 1 cfg.jobs
  let optProfile = if cfg.options.devMode then Dev else Release
  preloaded <- liftEffect $
    Profile.measureEffect cfg.profile "cache.load" ""
      (ModuleCache.preloadBuildWithWarm jobs cfg.warmMetas session)
  let
    needed =
      Set.fromFoldable (Array.concat (Array.fromFoldable (Map.values preloaded.schedulingHints)))
  pboPool <- liftEffect $ Parallel.newJobPool jobs
  trPool <- liftEffect $ Parallel.newJobPool jobs
  trMap <- liftEffect Parallel.newFutureMap
  cgFutures <- liftEffect Bin.newOwnerStore
  pendingRef <- liftEffect $ Ref.new (Nil :: List PendingItem)
  readsRef <- liftEffect $ Ref.new (Map.empty :: Map String Observation.Reads)
  let
    scheduler = makeCachedScheduler cfg session preloaded ffiInfos needed emitModular emitBundle
      pboPool
      trPool
      trMap
      cgFutures
    observer =
      { onSkipModule: \env (Module m) view ->
          liftEffect $ ModuleCache.validateCandidate session preloaded env.moduleIndex m.name view
      , onReads: \_ (Module m) reads ->
          liftEffect $ Ref.modify_ (Map.insert (unwrap m.name) reads) readsRef
      }
    onReuse _ _ bMod = liftEffect do
      Profile.restoredModule cfg.profile (unwrap bMod.name)
      case Map.lookup (unwrap bMod.name) preloaded.loaded of
        Just entry -> Ref.modify_ (Cons (PendingRestored entry)) pendingRef
        Nothing -> throwException (error ("Missing module cache entry for " <> unwrap bMod.name))
    onCodegen env _ bMod _ = liftEffect do
      fut <- Parallel.takeOrSpawnFuture trPool trMap env.moduleIndex \_ -> do
        tr <- translateAndPublish cfg (Just preloaded) preloaded.ownerExports cgFutures
          session.indexByName
          env.moduleIndex
          ffiInfos
          bMod
        emitTranslated cfg (Just { session, preloaded }) emitModular emitBundle tr
      Bin.putOwner cgFutures (unwrap bMod.name) fut
      Ref.modify_ (Cons (PendingFresh fut)) pendingRef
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

makeCachedScheduler
  :: GenerateConfig
  -> ModuleCache.CacheSession
  -> ModuleCache.PreloadedBuild
  -> Map ModuleName PyFfiFileInfo
  -> Set String
  -> Boolean
  -> Boolean
  -> Parallel.JobPool
  -> Parallel.JobPool
  -> Parallel.FutureMap ModuleOutcome
  -> Bin.OwnerStore (Parallel.Future ModuleOutcome)
  -> JobScheduler Aff
makeCachedScheduler
  cfg
  session
  preloaded
  ffiInfos
  needed
  emitModular
  emitBundle
  pboPool
  trPool
  trMap
  cgFutures =
  { fork: \task -> liftEffect $ Parallel.forkRaw pboPool $ runAff_
      ( case _ of
          Left err -> Parallel.failJob pboPool (message err)
          Right job -> do
            when (Profile.enabled cfg.profile && not job.cached) $
              Profile.recordOptimization cfg.profile (unwrap job.backendMod.name) job.attemptMillis
            when
              ( not job.cached && Set.isEmpty job.pendingDeps
                  && Set.member (unwrap job.backendMod.name) needed
              )
              do
                mbTr <- tryEagerTranslateAndPublish cfg preloaded ffiInfos cgFutures session
                  job.index
                  job.backendMod
                for_ mbTr \tr -> do
                  fut <- Parallel.spawnFuture trPool \_ ->
                    emitTranslated cfg (Just { session, preloaded }) emitModular emitBundle tr
                  Parallel.putFuture trMap job.index fut
            Parallel.completeJob pboPool job
      )
      (task unit)
  , await: liftEffect $ Parallel.awaitJob pboPool
  }

tryEagerTranslateAndPublish
  :: GenerateConfig
  -> ModuleCache.PreloadedBuild
  -> Map ModuleName PyFfiFileInfo
  -> Bin.OwnerStore (Parallel.Future ModuleOutcome)
  -> ModuleCache.CacheSession
  -> Int
  -> BackendModule
  -> Effect (Maybe TranslatedFresh)
tryEagerTranslateAndPublish cfg preloaded ffiInfos cgFutures session curIdx backendMod = do
  let extOwners = earlierOwners session.indexByName curIdx backendMod
  ready <- foldM
    (\ok o -> if ok then isJust <$> Bin.getOwner preloaded.ownerExports o else pure false)
    true
    extOwners
  if not ready then pure Nothing
  else Just <$>
    translateAndPublish cfg (Just preloaded) preloaded.ownerExports cgFutures session.indexByName
      curIdx
      ffiInfos
      backendMod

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
  stored <- Profile.measureEffect cfg.profile "cache.store" "" do
    saved <-
      if Array.null freshInputs then pure []
      else ModuleCache.storeFreshModules jobs session preloaded freshInputs
    ModuleCache.flushCacheIndex session preloaded
    pure saved
  let
    nextWarmMetas = foldl
      (\acc (Tuple k m) -> Map.insert k m acc)
      ( Map.fromFoldable $
          map (\e -> Tuple e.selfKey e.meta) (Array.fromFoldable (Map.values preloaded.loaded))
      )
      stored
  cfg.onWarmMetas nextWarmMetas
  session.recordSummary
    { hits: Array.length outcomes - misses, misses, stores: Array.length stored }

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
  PendingFresh fut -> do
    outcome <- Parallel.awaitFuture fut
    pure $ outcome
      { freshSave = map (\fs -> fs { reads = Map.lookup outcome.name readsMap }) outcome.freshSave }

generateUncached
  :: GenerateConfig -> Map ModuleName PyFfiFileInfo -> Boolean -> Boolean -> Aff Unit
generateUncached cfg ffiInfos emitModular emitBundle = do
  let jobs = max 1 cfg.jobs
  let optProfile = if cfg.options.devMode then Dev else Release
  let
    indexByName = Map.fromFoldable $
      Array.mapWithIndex (\i (Module m) -> Tuple (unwrap m.name) i) (Array.fromFoldable cfg.modules)
  pboPool <- liftEffect $ Parallel.newJobPool jobs
  trPool <- liftEffect $ Parallel.newJobPool jobs
  ownerExports <- liftEffect Bin.newOwnerStore
  cgFutures <- liftEffect Bin.newOwnerStore
  futsRef <- liftEffect $ Ref.new (Nil :: List (Parallel.Future ModuleOutcome))
  let
    scheduler = makeScheduler cfg pboPool
    onCodegen buildEnv _ backendMod _ = liftEffect do
      fut <- Parallel.spawnFuture trPool \_ -> do
        tr <- translateAndPublish cfg Nothing ownerExports cgFutures indexByName
          buildEnv.moduleIndex
          ffiInfos
          backendMod
        emitTranslated cfg Nothing emitModular emitBundle tr
      Bin.putOwner cgFutures (unwrap backendMod.name) fut
      Ref.modify_ (Cons fut) futsRef
  buildModulesParallelWithBindingLookupAndProfile optProfile Nothing Map.empty Map.empty pure
    Nothing
    Nothing
    (\_ _ _ -> pure unit)
    { jobs, scheduler, onStats: Nothing }
    (makeBuildOptions cfg onCodegen)
    cfg.modules
  liftEffect do
    futs <- Array.reverse <<< Array.fromFoldable <$> Ref.read futsRef
    outcomes <- Parallel.parMapEffect jobs Parallel.awaitFuture futs
    emitSharedOutputs cfg.profile cfg.options cfg.targetMains emitModular emitBundle outcomes
