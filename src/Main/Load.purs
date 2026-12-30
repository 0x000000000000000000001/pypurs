-- | Input discovery and lazy CoreFn loading for `Main` (embedded `mu` or `--from-corefn`).
module Main.Load
  ( useMuFrontend
  , loadInputs
  ) where

import Prelude

import Data.Array as Array
import Data.Either (Either(..))
import Data.Foldable (foldl, for_)
import Data.List (List)
import Data.List as List
import Data.Map as Map
import Data.Maybe (Maybe(..), isJust)
import Data.Newtype (unwrap)
import Data.Set (Set)
import Data.Set as Set
import Data.Traversable (traverse)
import Data.Tuple (Tuple(..))
import Effect (Effect)
import Effect.Aff (Aff, throwError)
import Effect.Class (liftEffect)
import Effect.Console as Console
import Effect.Exception (error)
import Effect.Ref as Ref
import Main.Daemon.Snapshot (WarmBackendRef)
import Main.Options (Options)
import Main.Selection as Selection
import Pypurs.Build.CoreFnInputs (LoadedInputs, loadCoreFnInputs)
import Pypurs.Build.Metrics as Metrics
import Pypurs.Build.Profile as Profile
import Pypurs.Build.StubCache as StubCache
import Pypurs.Frontend.Compile
  ( FrontendConfig
  , LazyFrontendResult
  , runMuFrontend
  , runMuFrontendLazy
  )
import Pypurs.Frontend.MuHost as Host
import PureScript.Backend.Optimizer.CoreFn (Ann, Module(..))
import PureScript.Backend.Optimizer.CoreFn.Sort (sortModules)
import Purlog.Demand (ModuleFacts)

useMuFrontend :: Options -> Effect Boolean
useMuFrontend options =
  if options.spagoMode || not (Array.null options.sources) then pure true
  else if options.fromCoreFn then pure false
  else do
    hasYaml <- Host.fileExists "spago.yaml"
    if not hasYaml then pure false
    else not <$> Host.hasCorefnOutput options.outputDir

loadInputs :: Maybe WarmBackendRef -> Profile.Profile -> Int -> Options -> Aff LoadedInputs
loadInputs mbWarmRef profile jobs options = do
  useMu <- liftEffect (useMuFrontend options)
  if useMu then loadMuInputs mbWarmRef options
  else do
    when (not options.fromCoreFn && not options.explicitOutputDir) do
      hasOut <- liftEffect (Host.fileExists options.outputDir)
      when (not hasOut)
        $ throwError
        $ error
            ( "no spago.yaml, --sources, or pre-generated " <> options.outputDir
                <> "/ found in this directory. Run 'pypurs init <dir>' or 'pypurs --help'."
            )
    Metrics.measureDetailed options.quiet (options.verbose || options.profileBuild)
      "load TAST + sort"
      \_ -> loadCoreFnInputs profile jobs options.outputDir

loadMuInputs :: Maybe WarmBackendRef -> Options -> Aff LoadedInputs
loadMuInputs mbWarmRef options = do
  warmState <- liftEffect case mbWarmRef of
    Nothing -> pure { muCache: Nothing, project: Nothing }
    Just w -> Ref.read w.mu
  let
    detailed = options.verbose || options.profileBuild
    lazyEligible = not options.noCache && not options.emitTcorefn
    frontendCfg =
      { workspaceDir: "."
      , spagoMode: options.spagoMode || Array.null options.sources
      , spagoTest: options.spagoTest
      , spagoPackage: options.spagoPackage
      , sources: options.sources
      , outputDir: options.outputDir
      , emitTcorefn: options.emitTcorefn
      , forceBuild: options.forceBuild
      , noCache: options.noCache
      , jsonErrors: options.jsonErrors
      , censorCodes: options.censorCodes
      , strictWarnings: options.strictWarnings
      , mainModule: options.mainModule
      , pruneToMain: isJust options.mainModule && not options.emitTcorefn
      , quiet: options.quiet
      , verbose: detailed
      , warmCache: warmState.muCache
      , cachedProject: warmState.project
      , expandFfiReachable: Selection.expandFfiReachable options.ffiDirs
      }
  Metrics.measureDetailed options.quiet detailed "mu frontend" \_ ->
    if not lazyEligible then do
      res <- runMuFrontend frontendCfg
      liftEffect $ for_ mbWarmRef \w ->
        Ref.write { muCache: res.warmCache, project: Just res.spagoProject } w.mu
      let digests = Map.fromFoldable (map (\e -> Tuple e.name e.digest) res.moduleEntries)
      pure
        { modules: res.modules
        , digests
        , demandFacts: Map.empty
        , cacheable: true
        , prepareFresh: pure
        , materializeAll: pure
        }
    else loadMuInputsLazy mbWarmRef options frontendCfg

loadMuInputsLazy :: Maybe WarmBackendRef -> Options -> FrontendConfig -> Aff LoadedInputs
loadMuInputsLazy mbWarmRef options cfg = do
  lazy <- runMuFrontendLazy cfg
  liftEffect $ for_ mbWarmRef \w ->
    Ref.write { muCache: lazy.warmCache, project: Just lazy.spagoProject } w.mu
  let
    stubsPath = options.outputDir <> "/.mu-cache/" <> StubCache.stubCacheFileName
    entryByName = Map.fromFoldable (map (\e -> Tuple e.name e) lazy.moduleEntries)
  diskStubs <- liftEffect (readInitialStubs mbWarmRef stubsPath)
  let
    needEager = Array.filter (needsEagerMaterialize lazy.compiledMap entryByName diskStubs)
      lazy.orderedKeys
  eagerMat <- lazy.materializeKeys needEager
  let
    realMap = Map.union lazy.compiledMap eagerMat
    updatedStubs = foldl
      ( \acc (Tuple k mod) -> case Map.lookup k entryByName of
          Just e -> Map.insert k (StubCache.extractStub e.digest mod) acc
          Nothing -> acc
      )
      diskStubs
      (Map.toUnfoldable realMap :: Array _)
  liftEffect $ for_ mbWarmRef \w -> Ref.write updatedStubs w.stubs
  when (not (Map.isEmpty realMap)) $ liftEffect $ StubCache.saveStubs stubsPath updatedStubs
  let
    built = Array.mapMaybe (buildStubModule realMap entryByName updatedStubs) lazy.orderedKeys
    placeholderNames = Set.fromFoldable $ Array.mapMaybe
      (\(Tuple (Module m) isStub) -> if isStub then Just (unwrap m.name) else Nothing)
      built
    digests = Map.fromFoldable (map (\e -> Tuple e.name e.digest) lazy.moduleEntries)
    demandFacts = collectStubFacts updatedStubs built
    hooks = makeLazyHooks lazy placeholderNames
  when (not options.quiet && (options.verbose || options.profileBuild))
    $ liftEffect
    $ Console.error
        ( "[pypurs] stubs: " <> show (Set.size placeholderNames) <> " cached, "
            <> show (Array.length needEager)
            <> " materialized"
        )
  pure
    { modules: sortModules (List.fromFoldable (map (\(Tuple m _) -> m) built))
    , digests
    , demandFacts
    , cacheable: true
    , prepareFresh: hooks.prepareFresh
    , materializeAll: hooks.materializeAll
    }

readInitialStubs :: Maybe WarmBackendRef -> String -> Effect (Map.Map String StubCache.ModuleStub)
readInitialStubs mbWarmRef stubsPath = do
  warmS <- case mbWarmRef of
    Nothing -> pure Map.empty
    Just w -> Ref.read w.stubs
  if Map.isEmpty warmS then StubCache.loadStubs stubsPath else pure warmS

needsEagerMaterialize
  :: Map.Map String (Module Ann)
  -> Map.Map String { digest :: String, name :: String, path :: String, deps :: Array String }
  -> Map.Map String StubCache.ModuleStub
  -> String
  -> Boolean
needsEagerMaterialize compiledMap entryByName diskStubs k =
  not (Map.member k compiledMap) &&
    case Map.lookup k entryByName, Map.lookup k diskStubs of
      Just e, Just s | s.digest == e.digest -> false
      _, _ -> true

buildStubModule
  :: Map.Map String (Module Ann)
  -> Map.Map String { digest :: String, name :: String, path :: String, deps :: Array String }
  -> Map.Map String StubCache.ModuleStub
  -> String
  -> Maybe (Tuple (Module Ann) Boolean)
buildStubModule realMap entryByName stubs k = case Map.lookup k realMap of
  Just mod -> Just (Tuple mod false)
  Nothing -> case Map.lookup k entryByName, Map.lookup k stubs of
    Just e, Just s -> Just (Tuple (StubCache.makePlaceholderModule e s) true)
    _, _ -> Nothing

collectStubFacts
  :: Map.Map String StubCache.ModuleStub
  -> Array (Tuple (Module Ann) Boolean)
  -> Map.Map String ModuleFacts
collectStubFacts stubs = Map.fromFoldable <<< Array.mapMaybe \(Tuple (Module m) _) ->
  map (\s -> Tuple (unwrap m.name) (StubCache.stubToModuleFacts s))
    (Map.lookup (unwrap m.name) stubs)

makeLazyHooks
  :: LazyFrontendResult
  -> Set String
  -> { prepareFresh :: Module Ann -> Aff (Module Ann)
     , materializeAll :: List (Module Ann) -> Aff (List (Module Ann))
     }
makeLazyHooks lazy placeholderNames = { prepareFresh, materializeAll }
  where
  prepareFresh mod@(Module m) =
    if not (Set.member (unwrap m.name) placeholderNames) then pure mod
    else liftEffect (lazy.materializeOne (unwrap m.name)) >>= case _ of
      Left err -> throwError (error err)
      Right actual -> pure actual

  materializeAll mods =
    let
      missing = Array.filter (\k -> Set.member k placeholderNames)
        (map (\(Module m) -> unwrap m.name) (Array.fromFoldable mods))
    in
      if Array.null missing then pure mods
      else do
        mat <- lazy.materializeKeys missing
        traverse
          ( \mod@(Module m) ->
              if not (Set.member (unwrap m.name) placeholderNames) then pure mod
              else case Map.lookup (unwrap m.name) mat of
                Just actual -> pure actual
                Nothing -> throwError (error ("Missing materialized module: " <> unwrap m.name))
          )
          mods
