-- | Discover, compile, and lazily restore typed source modules for pypurs.
module Pypurs.Frontend.Compile
  ( DaemonWarmState
  , FrontendConfig
  , FrontendResult
  , LazyFrontendResult
  , runMuFrontend
  , runMuFrontendLazy
  ) where

import Prelude

import Data.Array as Array
import Data.Either (Either(..))
import Data.Foldable (foldl, for_)
import Data.List (List(..))
import Data.List as List
import Data.Map (Map)
import Data.Map as Map
import Data.Maybe (Maybe(..), fromMaybe)
import Data.Set (Set)
import Data.Set as Set
import Data.String as String
import Data.String.Pattern (Pattern(..))
import Data.Tuple (Tuple(..))
import Effect (Effect)
import Effect.Aff (Aff, throwError)
import Effect.Class (liftEffect)
import Effect.Console as Console
import Effect.Exception (error)
import Mu.Api as Mu
import Pypurs.Frontend.Materialize (makeMaterializer, mergeConvertedModules)
import Pypurs.Frontend.MuHost as Host
import Pypurs.Frontend.Path (dedupPreserve)
import Pypurs.Frontend.SpagoSources (SpagoProject, discoverSpagoProject)
import PureScript.Backend.Optimizer.CoreFn (Ann, Module)
import PureScript.Backend.Optimizer.CoreFn.Sort (sortModules)

type DaemonWarmState =
  { muCache :: Maybe Mu.WarmMuCache
  , project :: Maybe SpagoProject
  }

type FrontendConfig =
  { workspaceDir :: String
  , spagoMode :: Boolean
  , spagoTest :: Boolean
  , spagoPackage :: Maybe String
  , sources :: Array String
  , outputDir :: String
  , emitTcorefn :: Boolean
  , forceBuild :: Boolean
  , noCache :: Boolean
  , jsonErrors :: Boolean
  , censorCodes :: Array String
  , strictWarnings :: Boolean
  , mainModule :: Maybe String
  , pruneToMain :: Boolean
  , quiet :: Boolean
  , verbose :: Boolean
  , warmCache :: Maybe Mu.WarmMuCache
  , cachedProject :: Maybe SpagoProject
  , expandFfiReachable ::
      Array String
      -> Array { name :: String, path :: String, deps :: Array String }
      -> Set String
      -> Effect (Set String)
  }

type FrontendResult =
  { modules :: List (Module Ann)
  , moduleEntries :: Array Mu.ModuleManifestEntry
  , warmCache :: Maybe Mu.WarmMuCache
  , spagoProject :: SpagoProject
  }

type LazyFrontendResult =
  { orderedKeys :: Array String
  , moduleEntries :: Array Mu.ModuleManifestEntry
  , compiledMap :: Map String (Module Ann)
  , materializeKeys :: Array String -> Aff (Map String (Module Ann))
  , materializeOne :: String -> Effect (Either String (Module Ann))
  , warmCache :: Maybe Mu.WarmMuCache
  , spagoProject :: SpagoProject
  }

type ScopePaths =
  { scopeKey :: String
  , scopePath :: String
  , fastScopePath :: String
  , pkgNameStr :: String
  }

runMuFrontend :: FrontendConfig -> Aff FrontendResult
runMuFrontend config = do
  lazy <- runMuFrontendLazy config
  let missingKeys = Array.filter (\k -> not (Map.member k lazy.compiledMap)) lazy.orderedKeys
  matMap <- lazy.materializeKeys missingKeys
  let
    fullMap = Map.union lazy.compiledMap matMap
    orderedMods = Array.mapMaybe (\k -> Map.lookup k fullMap) lazy.orderedKeys
  pure
    { modules: sortModules (List.fromFoldable orderedMods)
    , moduleEntries: lazy.moduleEntries
    , warmCache: lazy.warmCache
    , spagoProject: lazy.spagoProject
    }

runMuFrontendLazy :: FrontendConfig -> Aff LazyFrontendResult
runMuFrontendLazy config = do
  let paths = buildScopePaths config
  runCtx <- compileWithFastScope config paths
  res <- requireCompileResult config runCtx.proj runCtx.muRes
  targetEntries <- liftEffect (selectModuleEntries config res.moduleEntries)
  let
    muOpts = compileOptions config paths runCtx.proj.files
    targetSet = Set.fromFoldable (map _.name targetEntries)
    targetOrderedKeys = Array.filter (\k -> Set.member k targetSet) res.orderedKeys
    targetCompiled = Array.filter (\m -> Set.member m.modKey targetSet) res.compiled
    compiledMap = mergeConvertedModules Map.empty targetCompiled
    reachablePaths = map _.path targetEntries
  when
    ( not config.noCache && config.spagoMode && Array.null config.sources && paths.scopeKey /= ""
        && (not runCtx.usedFast || Array.length reachablePaths /= Array.length runCtx.proj.files)
    )
    ( liftEffect $ void $
        Host.saveFastSpagoScope paths.fastScopePath paths.scopeKey "spago.yaml" "spago.lock"
          config.spagoTest
          paths.pkgNameStr
          runCtx.proj.packageDirs
          runCtx.proj.censorWarnings
          reachablePaths
    )
  when (not config.quiet && config.verbose) do
    let
      compiledCount = Map.size compiledMap
      totalCount = Array.length targetOrderedKeys
      cachedCount = totalCount - compiledCount
    liftEffect $ Console.error
      ( "[pypurs] mu: " <> show compiledCount <> " compiled, " <> show cachedCount
          <> " cached ("
          <> show totalCount
          <> " total)"
          <> (if config.emitTcorefn then " [+tcorefn]" else " [in-memory]")
      )
  let entryPaths = Map.fromFoldable (map (\e -> Tuple e.name e.path) targetEntries)
  mat <- liftEffect $ makeMaterializer muOpts entryPaths compiledMap
  let
    cachedProj =
      if paths.scopeKey /= "" && not (Array.null reachablePaths) then
        runCtx.proj { files = reachablePaths }
      else
        runCtx.proj
  pure
    { orderedKeys: targetOrderedKeys
    , moduleEntries: targetEntries
    , compiledMap
    , materializeKeys: mat.materializeKeys
    , materializeOne: mat.materializeOne
    , warmCache: res.warmCache
    , spagoProject: cachedProj
    }

buildScopePaths :: FrontendConfig -> ScopePaths
buildScopePaths config =
  let
    cacheDir = config.outputDir <> "/.mu-cache"
    scopeKey = case config.mainModule of
      Just mainMod | config.pruneToMain && mainMod /= "" -> mainMod
      _ -> ""
  in
    { scopeKey
    , scopePath: cacheDir <> "/prune-scope.txt"
    , fastScopePath: cacheDir <> "/spago-fast-v1.json"
    , pkgNameStr: fromMaybe "" config.spagoPackage
    }

compileOptions :: FrontendConfig -> ScopePaths -> Array String -> Mu.CompileOptions
compileOptions config paths allPaths =
  let
    prePruneFilter =
      if paths.scopeKey == "" then Nothing
      else Just
        { scopeKey: paths.scopeKey
        , select: \nodes -> selectReachableNodes config allPaths paths.scopeKey nodes
        }
  in
    (Mu.defaultCompileOptions config.outputDir)
      { cacheDir = Just (config.outputDir <> "/.mu-cache")
      , emitCoreFnJson = config.emitTcorefn
      , skipSourceUsage = not config.emitTcorefn
      , quiet = true
      , expandGlobs = false
      , forceAll = config.forceBuild || config.noCache
      , skipCacheWrite = config.noCache
      , pruneFilter = prePruneFilter
      , warmCache = config.warmCache
      }

compileWithFastScope
  :: FrontendConfig
  -> ScopePaths
  -> Aff
       { proj :: SpagoProject
       , muRes :: Either (Array Mu.Diagnostic) Mu.CompileResult
       , usedFast :: Boolean
       }
compileWithFastScope config paths = case config.cachedProject of
  Just proj | not config.forceBuild && not config.noCache && not (Array.null proj.files) -> do
    muRes <- liftEffect
      (Mu.compileFilesWithHost Host.muHost (compileOptions config paths proj.files) proj.files)
    case muRes of
      Right res -> pure { proj, muRes: Right res, usedFast: true }
      Left _ -> compileFull
  _ -> do
    fastHit <-
      if
        config.spagoMode && Array.null config.sources && not config.forceBuild && not config.noCache
          && paths.scopeKey /= "" then
        liftEffect $ Host.tryFastSpagoScope paths.fastScopePath paths.scopePath paths.scopeKey
          "spago.yaml"
          "spago.lock"
          config.spagoTest
          paths.pkgNameStr
      else pure { ok: false, files: [], packageDirs: [], censorWarnings: [] }
    if fastHit.ok then do
      resFast <- liftEffect
        ( Mu.compileFilesWithHost Host.muHost (compileOptions config paths fastHit.files)
            fastHit.files
        )
      case resFast of
        Right res -> pure
          { proj:
              { files: fastHit.files
              , packageDirs: fastHit.packageDirs
              , censorWarnings: fastHit.censorWarnings
              }
          , muRes: Right res
          , usedFast: true
          }
        Left _ -> compileFull
    else compileFull
  where
  compileFull = do
    proj <- discoverSources config
    muRes <- liftEffect
      (Mu.compileFilesWithHost Host.muHost (compileOptions config paths proj.files) proj.files)
    pure { proj, muRes, usedFast: false }

discoverSources :: FrontendConfig -> Aff SpagoProject
discoverSources config = do
  project <-
    if config.spagoMode then do
      res <- liftEffect
        ( discoverSpagoProject
            { includeTests: config.spagoTest
            , packageName: config.spagoPackage
            , workspaceDir: config.workspaceDir
            }
        )
      case res of
        Left err -> throwError (error err)
        Right proj -> pure proj
    else pure { files: [], packageDirs: [], censorWarnings: [] }
  explicitFiles <-
    if Array.null config.sources then pure []
    else liftEffect (Host.expandGlobs config.sources)
  let allFiles = dedupPreserve (project.files <> explicitFiles)
  when (Array.null allFiles) $
    throwError (error "pypurs: no PureScript source files found for --spago/--sources")
  pure (project { files = allFiles })

requireCompileResult
  :: FrontendConfig
  -> SpagoProject
  -> Either (Array Mu.Diagnostic) Mu.CompileResult
  -> Aff Mu.CompileResult
requireCompileResult config project = case _ of
  Left diags -> do
    liftEffect do
      if config.jsonErrors then
        Host.printLine (Mu.diagnosticsToPursJson [] diags)
      else
        for_ diags \d -> Host.printErrLine (Mu.formatDiagnosticText d)
    throwError (error ("mu frontend failed with " <> show (Array.length diags) <> " error(s)"))
  Right res -> do
    let
      censorSet = Set.fromFoldable (config.censorCodes <> project.censorWarnings)
      filteredWarnings =
        if Set.member "all" censorSet then []
        else Array.filter (\w -> not (Set.member w.code censorSet)) res.warnings
    liftEffect do
      if config.jsonErrors then
        Host.printLine (Mu.diagnosticsToPursJson filteredWarnings [])
      else
        for_ filteredWarnings \w -> Host.printErrLine (Mu.formatDiagnosticText w)
    when (config.strictWarnings && not (Array.null filteredWarnings)) $
      throwError
        ( error
            ( "mu frontend failed under --strict with " <> show (Array.length filteredWarnings) <>
                " warning(s)"
            )
        )
    pure res

selectModuleEntries
  :: FrontendConfig
  -> Array Mu.ModuleManifestEntry
  -> Effect (Array Mu.ModuleManifestEntry)
selectModuleEntries config entries = case config.mainModule of
  Just mainMod | config.pruneToMain && mainMod /= "" -> do
    let
      graph = map (\e -> { name: e.name, path: e.path, deps: e.deps }) entries
      depMap = foldl (\acc e -> Map.insert e.name e.deps acc) Map.empty entries
      baseKeep = reachableFromDepMap mainMod depMap
    keep <- config.expandFfiReachable (map _.path entries) graph baseKeep
    pure (Array.filter (\e -> Set.member e.name keep) entries)
  _ -> pure entries

selectReachableNodes
  :: FrontendConfig
  -> Array String
  -> String
  -> Array { name :: String, path :: String, depsCsv :: String }
  -> Effect (Set String)
selectReachableNodes config allPaths root nodes =
  let
    graph = map
      ( \n ->
          { name: n.name
          , path: n.path
          , deps: Array.filter (_ /= "") (String.split (Pattern ",") n.depsCsv)
          }
      )
      nodes
    depMap = foldl (\acc n -> Map.insert n.name n.deps acc) Map.empty graph
    baseKeep = reachableFromDepMap root depMap
  in
    config.expandFfiReachable allPaths graph baseKeep

reachableFromDepMap :: String -> Map String (Array String) -> Set String
reachableFromDepMap root depMap =
  if not (Map.member root depMap) then Map.keys depMap
  else go Set.empty (List.singleton root)
  where
  go visited = case _ of
    Nil -> visited
    Cons cur rest ->
      if Set.member cur visited then go visited rest
      else
        let
          visited' = Set.insert cur visited
          deps = fromMaybe [] (Map.lookup cur depMap)
          next = foldl (\q d -> if Set.member d visited' then q else Cons d q) rest deps
        in
          go visited' next
