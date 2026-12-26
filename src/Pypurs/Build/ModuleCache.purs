-- | Observation-driven persistent modular disk cache v2 with early cutoff
-- | for pypurs (identical semantics on JS and native Rust hosts).
module Pypurs.Build.ModuleCache
  ( module Pypurs.Build.ModuleCache.Types
  , prepareCacheSession
  , preloadBuild
  , preloadBuildWithWarm
  , publishOwner
  , validateCandidate
  , loadCachedImpls
  , loadCachedPyOrFail
  , recordDiskStat
  , flushCacheIndex
  , storeFreshModules
  ) where

import Prelude

import Data.Array as Array
import Data.Either (Either(..))
import Data.Foldable (foldM, foldl)
import Data.Map (Map)
import Data.Map as Map
import Data.Maybe (Maybe(..), isJust, maybe)
import Data.Newtype (unwrap)
import Data.Set (Set)
import Data.Set as Set
import Data.Tuple (Tuple(..))
import Effect (Effect)
import Effect.Console as Console
import Effect.Exception (error, throwException)
import Effect.Ref as Ref
import Pypurs.Build.CacheBin as Bin
import Pypurs.Build.CacheWire
  ( CachedImplSection
  , CachedMeta
  , CachedPy
  , ImplHash
  , ctorsToRecords
  , decodeImplSection
  , decodeMeta
  , decodePy
  , emptyHeaderModule
  , encodeAndHashImplSection
  , encodeMeta
  , encodePy
  , hashCtorRecords
  , recordsToCtors
  )
import Pypurs.Build.ModuleCache.Types
  ( CacheContext
  , CacheSession
  , FreshSaveInput
  , LoadedEntry
  , ModuleInput
  , OwnerExports
  , PreloadedBuild
  , cacheCorruptMarker
  , collectMetaOwners
  , decodeArityMap
  , encodeArityMap
  , planSelfKeys
  )
import Pypurs.Build.ModuleCache.Validate
  ( awaitUnavailable
  , collectReadDirectives
  , collectReadImpls
  , ctorOwnerKey
  , dictOwnerKey
  , pubOwnerKey
  , validateMetaReads
  )
import Pypurs.Build.Parallel as Parallel
import Pypurs.CodeGen.Convert.Env (CtorMetaMap, FnArityMap)
import Pypurs.PyAst.Names (mangleForeignModuleName, mangleModuleName)
import Pypurs.RuntimeNames as RN
import Pypurs.TastPass.StaticSpec.Support (StaticDicts)
import PureScript.Backend.Optimizer.Convert (BackendImplementations, BackendModule)
import PureScript.Backend.Optimizer.CoreFn (ModuleName(..))
import PureScript.Backend.Optimizer.Observation as Observation

prepareCacheSession :: CacheContext -> Array ModuleInput -> Effect (Maybe CacheSession)
prepareCacheSession ctx inputs = case planSelfKeys ctx inputs of
  Left reason -> Console.error ("[pypurs] cache disabled: " <> reason) *> pure Nothing
  Right planned -> do
    summaryRef <- Ref.new Nothing
    let
      report = Ref.read summaryRef >>= case _ of
        Nothing -> pure unit
        Just s -> Console.error $ "[pypurs] cache: " <> show s.hits <> " hits, "
          <> show s.misses
          <> " misses, "
          <> show s.stores
          <> " stores"
    pure $ Just
      { directory: ctx.outputDir <> "/.pypurs-cache"
      , outputDir: ctx.outputDir
      , emitModular: ctx.emitModular
      , emitBundle: ctx.emitBundle
      , devMode: ctx.devMode
      , baseDirectives: ctx.baseDirectives
      , selfKeys: planned.selfKeys
      , orderedNames: planned.orderedNames
      , indexByName: planned.indexByName
      , recordSummary: \s -> Ref.write (Just s) summaryRef
      , report
      }

preloadBuild :: Int -> CacheSession -> Effect PreloadedBuild
preloadBuild jobs = preloadBuildWithWarm jobs Map.empty

preloadBuildWithWarm :: Int -> Map String CachedMeta -> CacheSession -> Effect PreloadedBuild
preloadBuildWithWarm jobs warmMeta session = do
  index <- Bin.openCacheIndex session.directory session.outputDir
  live <- Bin.newLiveState
  implMemo <- Bin.newImplMemo
  ownerExports <- Bin.newOwnerStore
  rawLoaded <- Parallel.parMapEffect jobs (loadOne warmMeta index session) session.orderedNames
  let loadedMap = Map.fromFoldable (map (\e -> Tuple e.name e) (Array.catMaybes rawLoaded))
  let initial = classifyLoaded loadedMap session.orderedNames
  let provenArr = Array.fromFoldable (Map.values initial.provenHitsMap)
  let
    pub e = publishFromMeta session implMemo loadedMap live ownerExports e.meta *> Bin.recordHit
      live
      e.name
  void $ Parallel.parMapEffect jobs pub provenArr
  let
    mkHdr e = Tuple e.name (emptyHeaderModule (ModuleName e.name) e.meta.directives)
    restoredHeaders = Map.fromFoldable (map mkHdr provenArr)
  pure
    { index
    , live
    , implMemo
    , ownerExports
    , loaded: loadedMap
    , restoredHeaders
    , candidates: initial.candidates
    , schedulingHints: initial.hints
    , provenHits: initial.provenHits
    }

loadOne
  :: Map String CachedMeta -> Bin.CacheIndex -> CacheSession -> String -> Effect (Maybe LoadedEntry)
loadOne warmMeta index session name = case Map.lookup name session.selfKeys of
  Nothing -> pure Nothing
  Just selfKey -> do
    mbMeta <- case Map.lookup selfKey warmMeta of
      Just cached -> pure (Just cached)
      Nothing -> do
        bytes <- Bin.loadCacheMetaIndexed index session.directory selfKey name
        if not (Bin.binBytesOk bytes) then pure Nothing
        else decodeMeta bytes
    case mbMeta of
      Nothing -> pure Nothing
      Just meta ->
        if meta.moduleName /= name then pure Nothing
        else if session.emitModular && not meta.hasModular then pure Nothing
        else if session.emitBundle && not meta.hasBundle then pure Nothing
        else do
          diskOk <-
            if session.emitModular then checkDiskFiles index session name meta else pure true
          pure (Just { name, selfKey, meta, diskOk })

checkDiskFiles :: Bin.CacheIndex -> CacheSession -> String -> CachedMeta -> Effect Boolean
checkDiskFiles index session name meta = do
  let mn = ModuleName name
  let pyRel = RN.packageDir <> "/" <> mangleModuleName mn <> ".py"
  pyOk <- Bin.fileMatchesSha256Indexed index session.outputDir pyRel meta.modularSha
  if not pyOk then pure false
  else if not meta.hasForeign then pure true
  else do
    let ffiRel = RN.packageDir <> "/" <> mangleForeignModuleName mn <> ".py"
    Bin.fileMatchesSha256Indexed index session.outputDir ffiRel meta.foreignSha

classifyLoaded
  :: Map String LoadedEntry
  -> Array String
  -> { candidates :: Map String LoadedEntry
     , hints :: Map String (Array String)
     , provenHits :: Set String
     , provenHitsMap :: Map String LoadedEntry
     }
classifyLoaded loaded orderedNames =
  let
    step acc name = case Map.lookup name loaded of
      Nothing -> acc
      Just entry ->
        let
          owners = collectMetaOwners entry.meta
          allProven = Array.all (\o -> Set.member o acc.provenHits) owners
        in
          if allProven then
            acc
              { provenHits = Set.insert name acc.provenHits
              , provenHitsMap = Map.insert name entry acc.provenHitsMap
              }
          else
            acc
              { candidates = Map.insert name entry acc.candidates
              , hints = Map.insert name owners acc.hints
              }
  in
    foldl step
      { candidates: Map.empty
      , hints: Map.empty
      , provenHits: Set.empty
      , provenHitsMap: Map.empty
      }
      orderedNames

publishFromMeta
  :: CacheSession
  -> Bin.ImplMemo
  -> Map String LoadedEntry
  -> Bin.LiveState
  -> Bin.OwnerStore OwnerExports
  -> CachedMeta
  -> Effect Unit
publishFromMeta session implMemo loadedMap live ownerExports meta =
  let
    mn = ModuleName meta.moduleName
    hasDicts = not (Array.null meta.dictHashes)
    loadDicts =
      if not hasDicts then pure Map.empty
      else _.exportedDicts <$> loadCachedSection session implMemo loadedMap meta.moduleName
  in
    publishOwner live ownerExports meta.moduleName meta.implHashes meta.dictHashes
      (recordsToCtors mn meta.ctors)
      meta.ctorsHash
      (decodeArityMap mn meta.arities)
      hasDicts
      loadDicts

publishOwner
  :: Bin.LiveState
  -> Bin.OwnerStore OwnerExports
  -> String
  -> Array ImplHash
  -> Array ImplHash
  -> CtorMetaMap
  -> String
  -> FnArityMap
  -> Boolean
  -> Effect StaticDicts
  -> Effect Unit
publishOwner
  live
  ownerExports
  owner
  implHashes
  dictHashes
  ctors
  ctorsHash
  arities
  hasDicts
  loadDicts = do
  Bin.setOwnerImplHashes live owner (map _.ident implHashes) (map _.hash implHashes)
  Bin.setOwnerImplHashes live (dictOwnerKey owner) (map _.ident dictHashes) (map _.hash dictHashes)
  Bin.setOwnerImplHashes live (ctorOwnerKey owner) [ "" ] [ ctorsHash ]
  let arityPairs = Map.toUnfoldable (encodeArityMap arities) :: Array _
  Bin.setOwnerArities live owner (map (\(Tuple k _) -> k) arityPairs)
    (map (\(Tuple _ v) -> v) arityPairs)
  Bin.putOwner ownerExports owner { ctors, ctorsHash, arities, hasDicts, loadDicts }
  Bin.recordHit live (pubOwnerKey owner)

validateCandidate
  :: CacheSession
  -> PreloadedBuild
  -> Int
  -> ModuleName
  -> Observation.View
  -> Effect (Maybe BackendModule)
validateCandidate session preloaded curIdx modName view =
  case Map.lookup (unwrap modName) preloaded.candidates of
    Nothing -> pure Nothing
    Just entry -> do
      let
        isEarlier owner = maybe false (_ < curIdx) (Map.lookup owner session.indexByName)
        earlierOwners = Array.filter isEarlier (collectMetaOwners entry.meta)
      awaitUnavailable view earlierOwners
      waiting <- view.pending
      if waiting then pure (Just (emptyHeaderModule modName entry.meta.directives))
      else do
        allPub <- foldM
          (\ok o -> if ok then Bin.wasHit preloaded.live (pubOwnerKey o) else pure false)
          true
          earlierOwners
        if not allPub then pure Nothing
        else do
          matched <- validateMetaReads preloaded.live view isEarlier entry.meta
          waitingAfter <- view.pending
          if waitingAfter then pure (Just (emptyHeaderModule modName entry.meta.directives))
          else if matched then do
            publishFromMeta session preloaded.implMemo preloaded.loaded preloaded.live
              preloaded.ownerExports
              entry.meta
            Bin.recordHit preloaded.live entry.name
            pure (Just (emptyHeaderModule modName entry.meta.directives))
          else pure Nothing

loadCachedSection
  :: CacheSession -> Bin.ImplMemo -> Map String LoadedEntry -> String -> Effect CachedImplSection
loadCachedSection session implMemo loadedMap ownerName =
  Bin.getOrLoad implMemo ownerName \_ -> case Map.lookup ownerName loadedMap of
    Nothing -> throwException (error ("Missing module cache entry for " <> ownerName))
    Just entry -> do
      bytes <- Bin.loadCacheImpl session.directory entry.selfKey entry.name
      decodeImplSection bytes >>= case _ of
        Just sec -> pure sec
        Nothing -> do
          Bin.removeCacheFile session.directory entry.selfKey
          throwException (error cacheCorruptMarker)

loadCachedImpls :: CacheSession -> PreloadedBuild -> String -> Effect BackendImplementations
loadCachedImpls session preloaded ownerName =
  _.implementations <$> loadCachedSection session preloaded.implMemo preloaded.loaded ownerName

loadCachedPyOrFail :: CacheSession -> LoadedEntry -> Effect CachedPy
loadCachedPyOrFail session entry = do
  bytes <- Bin.loadCacheJs session.directory entry.selfKey entry.name
  decodePy bytes >>= case _ of
    Just py -> pure py
    Nothing -> do
      Bin.removeCacheFile session.directory entry.selfKey
      throwException (error cacheCorruptMarker)

recordDiskStat :: CacheSession -> PreloadedBuild -> String -> String -> Effect Unit
recordDiskStat session preloaded relPath sha =
  Bin.recordDiskStat preloaded.index session.outputDir relPath sha

flushCacheIndex :: CacheSession -> PreloadedBuild -> Effect Unit
flushCacheIndex session preloaded =
  let
    activeKeys = Array.mapMaybe (\n -> Map.lookup n session.selfKeys) session.orderedNames
    activeRelPaths = Array.concatMap
      ( \n ->
          let
            mn = ModuleName n
          in
            [ RN.packageDir <> "/" <> mangleModuleName mn <> ".py"
            , RN.packageDir <> "/" <> mangleForeignModuleName mn <> ".py"
            ]
      )
      session.orderedNames
  in
    Bin.flushCacheIndex preloaded.index session.directory activeKeys activeRelPaths

storeFreshModules
  :: Int
  -> CacheSession
  -> PreloadedBuild
  -> Array FreshSaveInput
  -> Effect (Array (Tuple String CachedMeta))
storeFreshModules jobs session preloaded inputs = do
  Bin.freezeLiveState preloaded.live
  results <- Parallel.parMapEffect jobs (storeOne session preloaded) inputs
  pure (Array.catMaybes results)

storeOne
  :: CacheSession -> PreloadedBuild -> FreshSaveInput -> Effect (Maybe (Tuple String CachedMeta))
storeOne session preloaded inp = case Map.lookup inp.name session.selfKeys of
  Nothing -> pure Nothing
  Just selfKey -> do
    encImpl <- case inp.encodedImpl of
      Just e -> pure e
      Nothing -> encodeAndHashImplSection inp.backend.implementations inp.exportedDicts
    mbReadImpls <- case inp.reads of
      Nothing -> pure (Just [])
      Just reads -> collectReadImpls preloaded.live reads.implementations
    case mbReadImpls of
      Nothing -> pure Nothing
      Just readImpls -> do
        let
          ctors = ctorsToRecords inp.ctors
          meta =
            { moduleName: inp.name
            , hasModular: isJust inp.modularPy
            , modularSha: inp.modularSha
            , hasBundle: isJust inp.bundleBlock
            , hasForeign: inp.hasForeign
            , foreignSha: inp.foreignSha
            , runtimeHelpers: inp.runtimeHelpers
            , directives: inp.backend.directives
            , ctors
            , ctorsHash: hashCtorRecords ctors
            , arities: encodeArityMap inp.arities
            , implHashes: encImpl.implHashes
            , dictHashes: encImpl.dictHashes
            , readImpls
            , readDicts: inp.readDicts
            , readDirectives: collectReadDirectives inp.reads
            , readArities: inp.readArities
            , readCtors: inp.readCtors
            }
        metaBytes <- encodeMeta meta
        pyBytes <- encodePy { modularPy: inp.modularPy, bundleBlock: inp.bundleBlock }
        ok <- Bin.saveCacheFileIndexed preloaded.index session.directory selfKey inp.name metaBytes
          pyBytes
          encImpl.bytes
        pure (if ok then Just (Tuple selfKey meta) else Nothing)
