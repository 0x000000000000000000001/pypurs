-- | Main CLI driver for pypurs: embedded mu frontend (or --from-corefn),
-- | PBO optimization, modular cache v2, and typed Python 3.12+ code generation.
module Main (main, mainWithToolchain) where

import Prelude

import Data.Array as Array
import Data.Either (Either(..))
import Data.Foldable (foldl, for_)
import Data.List (List)
import Data.List as List
import Data.Map as Map
import Data.Maybe (Maybe(..), fromMaybe, isJust, maybe)
import Data.Newtype (unwrap)
import Data.Set (Set)
import Data.Set as Set
import Data.String as String
import Data.Traversable (traverse)
import Data.Tuple (Tuple(..))
import Effect (Effect)
import Effect.Aff (Aff, runAff_, throwError)
import Effect.Class (liftEffect)
import Effect.Console as Console
import Effect.Exception (error, message)
import Effect.Ref as Ref
import Main.Daemon as Daemon
import Main.Daemon.Snapshot (WarmBackendRef)
import Main.Generate as Generate
import Main.Init as Init
import Main.Options (Options)
import Main.Options as Options
import Main.Selection as Selection
import Main.Watch as Watch
import Pypurs.Analysis.PurlogDemand (applyDemand, formatDemandStats)
import Pypurs.Build.CacheBin as Bin
import Pypurs.Build.CoreFnInputs (LoadedInputs, loadCoreFnInputs)
import Pypurs.Build.Daemon as DaemonFfi
import Pypurs.Build.FfiDiagnostics as FfiDiag
import Pypurs.Build.Metrics as Metrics
import Pypurs.Build.Parallel as Parallel
import Pypurs.Build.Profile as Profile
import Pypurs.Build.StubCache as StubCache
import Pypurs.Foreign.PureFfi (extractPureFfiRules, hashPureFfiRules)
import Pypurs.Foreign.PyFiles (resolveForeignPy)
import Pypurs.Frontend.Compile
  ( FrontendConfig
  , LazyFrontendResult
  , runMuFrontend
  , runMuFrontendLazy
  )
import Pypurs.Frontend.MuHost as Host
import Pypurs.Frontend.MuHost.Dag as MuDag
import PureScript.Backend.Optimizer.CoreFn (Ann, Module(..), ModuleName)
import PureScript.Backend.Optimizer.CoreFn.Sort (sortModules)
import PureScript.Backend.Optimizer.Directives (parseDirectiveFile)
import PureScript.Backend.Optimizer.Directives.Defaults (defaultDirectives)
import PureScript.Backend.Optimizer.Semantics (InlineDirectiveMap)

type Toolchain =
  { pypursVersion :: String
  , pboVersion :: String
  , backend :: String
  , nodeVersion :: String
  , v8Version :: String
  , platform :: String
  , arch :: String
  }

foreign import cliArgs :: Effect (Array String)
foreign import exitFailure :: Effect Unit
foreign import exitSuccess :: Effect Unit
foreign import noPurlogEnv :: Effect Boolean

main :: Effect Unit
main = run

mainWithToolchain :: Toolchain -> Effect Unit
mainWithToolchain _ = run

run :: Effect Unit
run = do
  argsRaw <- cliArgs
  let expandedArgs = Options.expandArgs argsRaw
  if Array.elem "--help" expandedArgs || Array.elem "-h" expandedArgs then
    Console.log Options.usageText
  else if
    Array.elem "--version" expandedArgs || Array.elem "-V" expandedArgs
      || Array.elem "-v" expandedArgs then
    Console.log ("pypurs " <> Options.pypursVersion)
  else case Array.uncons argsRaw of
    Just { head: "init", tail } ->
      Init.runInit exitFailure tail
    Just { head: "daemon", tail } ->
      Daemon.runDaemonCommand exitFailure runBuildForDaemon tail
    _ -> case Options.parseOptions expandedArgs of
      Left err -> do
        Console.error ("[pypurs] error: " <> err)
        exitFailure
      Right options -> do
        envDaemon <- DaemonFfi.daemonEnvEnabled
        let
          useDaemon =
            not options.watch
              && not options.noDaemon
              && (options.daemon || (envDaemon && not options.noCache && not options.fromCoreFn))
        if useDaemon then do
          dRes <- Daemon.runViaDaemonClient options.daemonSocket argsRaw
          if not dRes.fallback then DaemonFfi.exitWithCode dRes.exitCode
          else runLocal false options
        else runLocal true options

runLocal :: Boolean -> Options -> Effect Unit
runLocal allowDaemonTip options = do
  MuDag.enableBatchMode
  t0 <- Metrics.now
  let
    runOnce =
      Metrics.measureWith options.quiet "backend total" \_ ->
        Profile.withProfile options.profileBuild \profile ->
          compile Nothing profile options
    action =
      if options.watch then Watch.runWatch options runOnce
      else runOnce
  runAff_ (onComplete t0 allowDaemonTip options) action
  where
  onComplete t0 allowTip opts = case _ of
    Right _ -> do
      when (allowTip && not opts.watch) (maybePrintDaemonTip t0 opts)
      exitSuccess
    Left err -> do
      Console.error ("[pypurs] error: " <> message err)
      exitFailure

maybePrintDaemonTip :: Number -> Options -> Effect Unit
maybePrintDaemonTip t0 options =
  when
    ( DaemonFfi.isDaemonSupported
        && not options.quiet
        && not options.jsonErrors
        && not options.profileBuild
        && not options.noDaemon
    )
    do
      t1 <- Metrics.now
      when (t1 - t0 >= 250.0) do
        tty <- DaemonFfi.isInteractiveStderr
        when tty $
          Console.error
            "[pypurs] tip: pass --daemon (or set PYPURS_DAEMON=1) for faster incremental rebuilds"

runBuildForDaemon :: Maybe WarmBackendRef -> Options -> Effect Int
runBuildForDaemon mbWarmRef options = do
  let
    runOnce =
      Metrics.measureWith options.quiet "backend total" \_ ->
        Profile.withProfile options.profileBuild \profile ->
          compile mbWarmRef profile options
  DaemonFfi.runAffSync runOnce >>= case _ of
    Right _ -> pure 0
    Left err -> do
      Console.error ("[pypurs] error: " <> err)
      pure 1

compile :: Maybe WarmBackendRef -> Profile.Profile -> Options -> Aff Unit
compile mbWarmRef profile options = do
  defaultJ <- liftEffect Parallel.defaultJobs
  noPurlog <- liftEffect noPurlogEnv
  let
    jobs = max 1 (fromMaybe defaultJ options.jobs)
    usePurlog = not options.devMode && isJust options.mainModule && not noPurlog
  loaded <- loadInputs mbWarmRef profile jobs usePurlog options
  let allModulesArr = Array.fromFoldable loaded.modules
  targetMains <- case Selection.selectTargetMains options.mainModule allModulesArr of
    Left err -> throwError (error err)
    Right ms -> pure ms
  foreignMap <-
    liftEffect
      ( Profile.measureEffect profile "ffi" ""
          (resolveForeignPy options.ffiDirs allModulesArr)
      ) >>= case _ of
      Left errs -> throwError (error (String.joinWith "\n" errs))
      Right m -> pure m
  let
    selectedModules = Selection.selectModules targetMains loaded.modules
    purlogActive = usePurlog && Array.length targetMains == 1
  applied <- liftEffect $ Profile.measurePure profile "purlog.demand" "" \_ ->
    applyDemand purlogActive options.mainModule selectedModules foreignMap loaded.digests
  when (applied.demand.enabled && (options.verbose || options.profileBuild))
    $ liftEffect
    $ Console.error (formatDemandStats applied.demand)
  let
    activeArr = Array.fromFoldable applied.modules
    directives = loadDefaultDirectives
    directivesHash = Bin.sha256Utf8 defaultDirectives
    pureFfiRules = extractPureFfiRules applied.foreignMap
    pureFfiHash = hashPureFfiRules pureFfiRules
  reportFfiDiagnostics options applied.foreignMap activeArr
  warmMetas <- liftEffect $ maybe (pure Map.empty) (Ref.read <<< _.metas) mbWarmRef
  let onWarmMetas nextMetas = for_ mbWarmRef \w -> Ref.write nextMetas w.metas
  Generate.generate
    { profile
    , options
    , jobs
    , directives
    , directivesHash
    , foreignMap: applied.foreignMap
    , pureFfiRules
    , pureFfiHash
    , digests: applied.digests
    , cacheable: loaded.cacheable
    , targetMains
    , prepareFresh: loaded.prepareFresh
    , materializeAll: loaded.materializeAll
    , modules: applied.modules
    , warmMetas
    , onWarmMetas
    }

reportFfiDiagnostics :: Options -> Map.Map ModuleName String -> Array (Module Ann) -> Aff Unit
reportFfiDiagnostics options foreignMap activeArr = do
  ffiWarnings <- liftEffect $ FfiDiag.checkForeignModules foreignMap activeArr
  projCensor <- liftEffect $ FfiDiag.readProjectCensorCodes "."
  FfiDiag.reportWarnings
    { quiet: options.quiet
    , strictWarnings: options.strictWarnings
    , censorCodes: options.censorCodes <> projCensor
    }
    ffiWarnings

loadDefaultDirectives :: InlineDirectiveMap
loadDefaultDirectives = (parseDirectiveFile defaultDirectives).directives

useMuFrontend :: Options -> Effect Boolean
useMuFrontend options =
  if options.spagoMode || not (Array.null options.sources) then pure true
  else if options.fromCoreFn then pure false
  else do
    hasYaml <- Host.fileExists "spago.yaml"
    if not hasYaml then pure false
    else not <$> Host.hasCorefnOutput options.outputDir

loadInputs
  :: Maybe WarmBackendRef -> Profile.Profile -> Int -> Boolean -> Options -> Aff LoadedInputs
loadInputs mbWarmRef profile jobs usePurlog options = do
  useMu <- liftEffect (useMuFrontend options)
  if useMu then loadMuInputs mbWarmRef usePurlog options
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

loadMuInputs :: Maybe WarmBackendRef -> Boolean -> Options -> Aff LoadedInputs
loadMuInputs mbWarmRef usePurlog options = do
  warmState <- liftEffect case mbWarmRef of
    Nothing -> pure { muCache: Nothing, project: Nothing }
    Just w -> Ref.read w.mu
  let
    detailed = options.verbose || options.profileBuild
    lazyEligible = not options.noCache && not options.emitTcorefn && not usePurlog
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
    stubsPath = options.outputDir <> "/.mu-cache/pypurs-stubs-v1.bin"
    entryByName = Map.fromFoldable (map (\e -> Tuple e.name e) lazy.moduleEntries)
  diskStubs <- liftEffect do
    warmS <- case mbWarmRef of
      Nothing -> pure Map.empty
      Just w -> Ref.read w.stubs
    if Map.isEmpty warmS then StubCache.loadStubs stubsPath else pure warmS
  let
    needEager = Array.filter
      ( \k -> not (Map.member k lazy.compiledMap) &&
          case Map.lookup k entryByName, Map.lookup k diskStubs of
            Just e, Just s | s.digest == e.digest -> false
            _, _ -> true
      )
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
    built = Array.mapMaybe (buildOne realMap entryByName updatedStubs) lazy.orderedKeys
    placeholderNames = Set.fromFoldable $
      Array.mapMaybe
        (\(Tuple (Module m) isStub) -> if isStub then Just (unwrap m.name) else Nothing)
        built
    orderedMods = map (\(Tuple m _) -> m) built
    digests = Map.fromFoldable (map (\e -> Tuple e.name e.digest) lazy.moduleEntries)
    hooks = makeLazyHooks lazy placeholderNames
  pure
    { modules: sortModules (List.fromFoldable orderedMods)
    , digests
    , cacheable: true
    , prepareFresh: hooks.prepareFresh
    , materializeAll: hooks.materializeAll
    }
  where
  buildOne realMap entryByName stubs k = case Map.lookup k realMap of
    Just mod -> Just (Tuple mod false)
    Nothing -> case Map.lookup k entryByName, Map.lookup k stubs of
      Just e, Just s -> Just (Tuple (StubCache.makePlaceholderModule e s) true)
      _, _ -> Nothing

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
