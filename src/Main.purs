-- | Main CLI driver for pypurs: embedded mu frontend (or --from-corefn),
-- | PBO optimization, modular cache v2, and typed Python 3.12+ code generation.
module Main (main, mainWithToolchain) where

import Prelude

import Data.Array as Array
import Data.Either (Either(..))
import Data.Foldable (for_)
import Data.List (List)
import Data.Map as Map
import Data.Maybe (Maybe(..), fromMaybe, isJust, maybe)
import Data.String as String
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
import Main.Load (loadInputs)
import Main.Options (Options)
import Main.Options as Options
import Main.Selection as Selection
import Main.Watch as Watch
import Pypurs.Analysis.PurlogDemand (applyDemand, formatDemandStats, pruneModuleWithDemand)
import Pypurs.Build.CacheBin as Bin
import Pypurs.Build.CoreFnInputs (LoadedInputs)
import Pypurs.Build.Daemon as DaemonFfi
import Pypurs.Build.FfiDiagnostics as FfiDiag
import Pypurs.Build.Metrics as Metrics
import Pypurs.Build.Parallel as Parallel
import Pypurs.Build.Profile as Profile
import Pypurs.Foreign.PureFfi (extractPureFfiRules, hashPureFfiRules)
import Pypurs.Foreign.PyFiles (resolveForeignPy)
import Pypurs.Frontend.MuHost.Dag as MuDag
import PureScript.Backend.Optimizer.CoreFn (Ann, Module, ModuleName)
import PureScript.Backend.Optimizer.Directives (parseDirectiveFile)
import PureScript.Backend.Optimizer.Directives.Defaults (defaultDirectives)
import PureScript.Backend.Optimizer.Semantics (InlineDirectiveMap)
import Purlog.Demand (DemandResult)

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
  loaded <- loadInputs mbWarmRef profile jobs options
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
    selectedModules = Selection.selectModules targetMains foreignMap loaded.modules
    purlogActive = usePurlog && Array.length targetMains == 1
  applied <- liftEffect $ Profile.measurePure profile "purlog.demand" "" \_ ->
    applyDemand purlogActive options.mainModule selectedModules loaded.demandFacts foreignMap
      loaded.digests
  when (applied.demand.enabled && (options.verbose || options.profileBuild))
    $ liftEffect
    $ Console.error (formatDemandStats applied.demand)
  let
    activeArr = Array.fromFoldable applied.modules
    directives = loadDefaultDirectives
    directivesHash = Bin.sha256Utf8 defaultDirectives
    pureFfiRules = extractPureFfiRules applied.foreignMap
    pureFfiHash = hashPureFfiRules pureFfiRules
    hooks = wrapLazyHooks applied.demand loaded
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
    , prepareFresh: hooks.prepareFresh
    , materializeAll: hooks.materializeAll
    , modules: applied.modules
    , warmMetas
    , onWarmMetas
    }

wrapLazyHooks
  :: DemandResult
  -> LoadedInputs
  -> { prepareFresh :: Module Ann -> Aff (Module Ann)
     , materializeAll :: List (Module Ann) -> Aff (List (Module Ann))
     }
wrapLazyHooks demand loaded =
  if demand.enabled then
    { prepareFresh: \m -> pruneModuleWithDemand demand <$> loaded.prepareFresh m
    , materializeAll: \ms -> map (pruneModuleWithDemand demand) <$> loaded.materializeAll ms
    }
  else
    { prepareFresh: loaded.prepareFresh
    , materializeAll: loaded.materializeAll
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
