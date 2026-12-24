-- | Main CLI driver for pypurs: embedded mu frontend (or --from-corefn),
-- | PBO optimization, and typed Python 3.12+ modular/bundle code generation.
module Main (main, mainWithToolchain) where

import Prelude

import Data.Array as Array
import Data.Either (Either(..))
import Data.Map as Map
import Data.Maybe (Maybe(..), fromMaybe, isJust)
import Data.String as String
import Effect (Effect)
import Effect.Aff (Aff, runAff_, throwError)
import Effect.Class (liftEffect)
import Effect.Console as Console
import Effect.Exception (error, message)
import Main.Generate as Generate
import Main.Init as Init
import Main.Options (Options)
import Main.Options as Options
import Main.Selection as Selection
import Main.Watch as Watch
import Pypurs.Build.CoreFnInputs (LoadedInputs, loadCoreFnInputs)
import Pypurs.Build.FfiDiagnostics as FfiDiag
import Pypurs.Build.Metrics as Metrics
import Pypurs.Build.Parallel as Parallel
import Pypurs.Build.Profile as Profile
import Pypurs.Foreign.PyFiles (resolveForeignPy)
import Pypurs.Frontend.Compile (runMuFrontend)
import Pypurs.Frontend.MuHost as Host
import Pypurs.Frontend.MuHost.Dag as MuDag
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
    _ -> case Options.parseOptions expandedArgs of
      Left err -> do
        Console.error ("[pypurs] error: " <> err)
        exitFailure
      Right options -> do
        MuDag.enableBatchMode
        let
          runOnce =
            Metrics.measureWith options.quiet "backend total" \_ ->
              Profile.withProfile options.profileBuild \profile ->
                compile profile options
          action =
            if options.watch then Watch.runWatch options runOnce
            else runOnce
        runAff_ onComplete action
  where
  onComplete = case _ of
    Right _ -> exitSuccess
    Left err -> do
      Console.error ("[pypurs] error: " <> message err)
      exitFailure

compile :: Profile.Profile -> Options -> Aff Unit
compile profile options = do
  defaultJ <- liftEffect Parallel.defaultJobs
  let jobs = max 1 (fromMaybe defaultJ options.jobs)
  loaded <- loadInputs profile jobs options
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
    selectedArr = Array.fromFoldable selectedModules
    directives = loadDefaultDirectives
  ffiWarnings <- liftEffect $ FfiDiag.checkForeignModules foreignMap selectedArr
  projCensor <- liftEffect $ FfiDiag.readProjectCensorCodes "."
  FfiDiag.reportWarnings
    { quiet: options.quiet
    , strictWarnings: options.strictWarnings
    , censorCodes: options.censorCodes <> projCensor
    }
    ffiWarnings
  Generate.generate
    { profile
    , options
    , jobs
    , directives
    , foreignMap
    , targetMains
    , modules: selectedModules
    }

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

loadInputs :: Profile.Profile -> Int -> Options -> Aff LoadedInputs
loadInputs profile jobs options = do
  useMu <- liftEffect (useMuFrontend options)
  if useMu then loadMuInputs options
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

loadMuInputs :: Options -> Aff LoadedInputs
loadMuInputs options = do
  let
    detailed = options.verbose || options.profileBuild
    frontendCfg =
      { workspaceDir: "."
      , spagoMode: options.spagoMode || Array.null options.sources
      , spagoTest: options.spagoTest
      , spagoPackage: options.spagoPackage
      , sources: options.sources
      , outputDir: options.outputDir
      , emitTcorefn: options.emitTcorefn
      , forceBuild: options.forceBuild
      , jsonErrors: options.jsonErrors
      , censorCodes: options.censorCodes
      , strictWarnings: options.strictWarnings
      , mainModule: options.mainModule
      , pruneToMain: isJust options.mainModule && not options.emitTcorefn
      , quiet: options.quiet
      , verbose: detailed
      }
  Metrics.measureDetailed options.quiet detailed "mu frontend" \_ -> do
    res <- runMuFrontend frontendCfg
    pure
      { modules: res.modules
      , digests: Map.empty
      , cacheable: true
      , prepareFresh: pure
      , materializeAll: pure
      }
