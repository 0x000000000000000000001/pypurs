-- | Parallel PBO + CodeGen + Python emission build driver for pypurs.
module Main.Generate
  ( GenerateConfig
  , generate
  ) where

import Prelude

import Data.Array as Array
import Data.Either (Either(..))
import Data.Foldable (foldl, for_)
import Data.List (List(..))
import Data.Map (Map)
import Data.Map as Map
import Data.Maybe (Maybe(..), isJust)
import Data.Newtype (unwrap)
import Data.Set (Set)
import Data.Set as Set
import Data.String as String
import Effect (Effect)
import Effect.Aff (Aff, runAff_)
import Effect.Class (liftEffect)
import Effect.Exception (message)
import Effect.Ref as Ref
import Main.Options (EmissionMode(..), Options)
import Pypurs.Build.FileEmission (mkdirAndWriteIfChanged)
import Pypurs.Build.Metrics as Metrics
import Pypurs.Build.Parallel as Parallel
import Pypurs.Build.Profile as Profile
import Pypurs.CodeGen.Convert
  ( CtorMetaMap
  , FnArityMap
  , codegenModule
  , defaultCodegenOptions
  , extractModuleCtors
  )
import Pypurs.CodeGen.Foreign (pyForeignSemantics)
import Pypurs.Foreign.Scan (PyFfiFileInfo, scanPyFfi)
import Pypurs.Frontend.Path (joinPath)
import Pypurs.Printer
  ( printBundleBlock
  , printBundleFromBlocks
  , printEntrypoint
  , printModularModule
  , printRuntime
  )
import Pypurs.PyAst.Names (mangleForeignModuleName, mangleModuleName)
import Pypurs.PyPass.Pipeline as PyPass
import Pypurs.RuntimeNames as RN
import PureScript.Backend.Optimizer.Builder
  ( BuildEnv
  , BuildOptions
  , JobScheduler
  , buildModulesParallelWithBindingLookupAndProfile
  )
import PureScript.Backend.Optimizer.Convert (BackendModule, OptimizationSteps)
import PureScript.Backend.Optimizer.CoreFn (Ann, Module, ModuleName(..))
import PureScript.Backend.Optimizer.Semantics (InlineDirectiveMap, OptimizationProfile(..))

type GenerateConfig =
  { profile :: Profile.Profile
  , options :: Options
  , jobs :: Int
  , directives :: InlineDirectiveMap
  , foreignMap :: Map ModuleName String
  , targetMains :: Array String
  , modules :: List (Module Ann)
  }

type ModuleOutcome =
  { name :: String
  , runtimeHelpers :: Set String
  , bundleBlock :: Maybe String
  }

generate :: GenerateConfig -> Aff Unit
generate cfg = do
  let
    opts = cfg.options
    emitModular = opts.emission /= EmitBundleOnly
    emitBundle = opts.emission /= EmitModular
    detailed = opts.verbose || opts.profileBuild
    jobs = max 1 cfg.jobs
    optProfile = if opts.devMode then Dev else Release
    ffiInfos = map scanPyFfi cfg.foreignMap
  Metrics.measureDetailed opts.quiet detailed "optimize + emit" \_ -> do
    pboPool <- liftEffect $ Parallel.newJobPool jobs
    ctorsRef <- liftEffect $ Ref.new (Map.empty :: CtorMetaMap)
    aritiesRef <- liftEffect $ Ref.new (Map.empty :: FnArityMap)
    outcomesRef <- liftEffect $ Ref.new (Nil :: List ModuleOutcome)
    let
      scheduler = makeScheduler cfg pboPool
      onCodegen _ _ backendMod _ = liftEffect do
        outcome <- translateAndEmit cfg ffiInfos ctorsRef aritiesRef emitModular emitBundle
          backendMod
        Ref.modify_ (Cons outcome) outcomesRef
    buildModulesParallelWithBindingLookupAndProfile
      optProfile
      Nothing
      Map.empty
      Map.empty
      pure
      Nothing
      Nothing
      (\_ _ _ -> pure unit)
      { jobs, scheduler, onStats: Nothing }
      (makeBuildOptions cfg onCodegen)
      cfg.modules
    liftEffect do
      outcomes <- Array.reverse <<< Array.fromFoldable <$> Ref.read outcomesRef
      emitSharedOutputs cfg emitModular emitBundle outcomes

makeScheduler :: GenerateConfig -> Parallel.JobPool -> JobScheduler Aff
makeScheduler cfg pboPool =
  { fork: \task -> liftEffect $ Parallel.forkRaw pboPool $ runAff_
      ( case _ of
          Left err -> Parallel.failJob pboPool (message err)
          Right job -> do
            when (Profile.enabled cfg.profile && not job.cached) $
              Profile.recordOptimization cfg.profile (unwrap job.backendMod.name) job.attemptMillis
            Parallel.completeJob pboPool job
      )
      (task unit)
  , await: liftEffect $ Parallel.awaitJob pboPool
  }

translateAndEmit
  :: GenerateConfig
  -> Map ModuleName PyFfiFileInfo
  -> Ref.Ref CtorMetaMap
  -> Ref.Ref FnArityMap
  -> Boolean
  -> Boolean
  -> BackendModule
  -> Effect ModuleOutcome
translateAndEmit cfg ffiInfos ctorsRef aritiesRef emitModular emitBundle backendMod = do
  prevCtors <- Ref.read ctorsRef
  prevArities <- Ref.read aritiesRef
  let
    modName = backendMod.name
    modNameStr = unwrap modName
    mbFfiInfo = Map.lookup modName ffiInfos
    mbForeignSrc = Map.lookup modName cfg.foreignMap
    cgOpts = defaultCodegenOptions { devMode = cfg.options.devMode }
  cgRes <- Profile.measurePure cfg.profile "translate" modNameStr \_ ->
    codegenModule cgOpts prevCtors prevArities mbFfiInfo backendMod
  let pyModule = PyPass.runPyPasses cfg.options.devMode cgRes.pyModule
  let modCtors = extractModuleCtors backendMod
  Ref.write (Map.union modCtors prevCtors) ctorsRef
  Ref.write (Map.union cgRes.arities prevArities) aritiesRef
  when emitModular do
    let pkgDir = joinPath cfg.options.outputDir RN.packageDir
    let pyCode = printModularModule pyModule (isJust mbForeignSrc)
    Profile.measureEffect cfg.profile "py.write" modNameStr do
      mkdirAndWriteIfChanged pkgDir (joinPath pkgDir (mangleModuleName modName <> ".py")) pyCode
      for_ mbForeignSrc \fSrc ->
        mkdirAndWriteIfChanged pkgDir (joinPath pkgDir (mangleForeignModuleName modName <> ".py"))
          (prependFfiHeader fSrc)
  let
    bundleBlock =
      if emitBundle then Just (printBundleBlock pyModule mbForeignSrc)
      else Nothing
  pure
    { name: modNameStr
    , runtimeHelpers: pyModule.runtimeHelpers
    , bundleBlock
    }

prependFfiHeader :: String -> String
prependFfiHeader src =
  let
    lines = String.split (String.Pattern "\n") src
    isFuture l = String.contains (String.Pattern "from __future__ import") l
    idx = Array.findLastIndex isFuture lines
  in
    case idx of
      Nothing -> "from .runtime import pypurs_export\n" <> src
      Just i ->
        let
          before = Array.take (i + 1) lines
          after = Array.drop (i + 1) lines
        in
          String.joinWith "\n" (before <> [ "from .runtime import pypurs_export" ] <> after)

emitSharedOutputs
  :: GenerateConfig -> Boolean -> Boolean -> Array ModuleOutcome -> Effect Unit
emitSharedOutputs cfg emitModular emitBundle outcomes = do
  let
    outDir = cfg.options.outputDir
    pkgDir = joinPath outDir RN.packageDir
    allHelpers = foldl (\acc o -> Set.union acc o.runtimeHelpers) Set.empty outcomes
    rtSrc = printRuntime allHelpers
  when emitModular do
    mkdirAndWriteIfChanged pkgDir (joinPath pkgDir "__init__.py") ""
    mkdirAndWriteIfChanged pkgDir (joinPath pkgDir RN.runtimeModuleFile) rtSrc
    for_ cfg.targetMains \mn -> do
      let modDir = joinPath outDir mn
      mkdirAndWriteIfChanged modDir (joinPath modDir "main.py") (printEntrypoint mn)
  when emitBundle do
    let blocks = Array.mapMaybe _.bundleBlock outcomes
    let fullRt = printRuntime Set.empty
    Profile.measureEffect cfg.profile "bundle" "" do
      for_ cfg.targetMains \mn -> do
        let modDir = joinPath outDir mn
        mkdirAndWriteIfChanged modDir (joinPath modDir "main.bundle.py")
          (printBundleFromBlocks (ModuleName mn) fullRt blocks)

makeBuildOptions
  :: GenerateConfig
  -> (BuildEnv -> Module Ann -> BackendModule -> OptimizationSteps -> Aff Unit)
  -> BuildOptions Aff
makeBuildOptions cfg onCodegenModule =
  { directives: cfg.directives
  , rewriteLimit: cfg.options.rewriteLimit
  , analyzeCustom: \_ _ -> Nothing
  , foreignSemantics: pyForeignSemantics
  , traceIdents: Set.empty
  , onPrepareModule: \_ m -> pure m
  , onSkipModule: \_ _ -> pure Nothing
  , onCodegenModule
  }
