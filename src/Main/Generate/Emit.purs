-- | Shared output emission, restoration, and PBO builder configuration helpers.
module Main.Generate.Emit
  ( GenerateConfig
  , ModuleOutcome
  , prependFfiHeader
  , foreignOutputSha
  , emitModulePy
  , restoreModularPy
  , emitSharedOutputs
  , makeScheduler
  , makeBuildOptions
  ) where

import Prelude

import Data.Array as Array
import Data.Either (Either(..))
import Data.Foldable (foldl, for_)
import Data.List (List)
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
import Effect.Exception (error, message, throwException)
import Main.Options (Options)
import Pypurs.Build.CacheBin as Bin
import Pypurs.Build.CacheWire (CachedMeta)
import Pypurs.Build.FileEmission (mkdirAndWriteIfChanged)
import Pypurs.Build.ModuleCache as ModuleCache
import Pypurs.Build.Parallel as Parallel
import Pypurs.Build.Profile as Profile
import Pypurs.CodeGen.Foreign (pyForeignSemantics)
import Pypurs.Foreign.PureFfi (PureFfiMap)
import Pypurs.Frontend.Path (joinPath)
import Pypurs.Printer
  ( printBundleBlock
  , printBundleFromBlocks
  , printEntrypoint
  , printModularModule
  , printRuntime
  )
import Pypurs.PyAst (PyModule)
import Pypurs.PyAst.Names (mangleForeignModuleName, mangleModuleName)
import Pypurs.RuntimeNames as RN
import PureScript.Backend.Optimizer.Builder (BuildEnv, BuildOptions, JobScheduler)
import PureScript.Backend.Optimizer.Convert (BackendModule, OptimizationSteps)
import PureScript.Backend.Optimizer.CoreFn (Ann, Module, ModuleName(..))
import PureScript.Backend.Optimizer.Semantics (InlineDirectiveMap)

type GenerateConfig =
  { profile :: Profile.Profile
  , options :: Options
  , jobs :: Int
  , directives :: InlineDirectiveMap
  , directivesHash :: String
  , foreignMap :: Map ModuleName String
  , pureFfiRules :: PureFfiMap
  , pureFfiHash :: String
  , digests :: Map String String
  , cacheable :: Boolean
  , targetMains :: Array String
  , prepareFresh :: Module Ann -> Aff (Module Ann)
  , materializeAll :: List (Module Ann) -> Aff (List (Module Ann))
  , modules :: List (Module Ann)
  , warmMetas :: Map String CachedMeta
  , onWarmMetas :: Map String CachedMeta -> Effect Unit
  }

type ModuleOutcome =
  { name :: String
  , runtimeHelpers :: Set String
  , bundleBlock :: Maybe String
  , freshSave :: Maybe ModuleCache.FreshSaveInput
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

foreignOutputSha :: String -> String
foreignOutputSha = Bin.sha256Utf8 <<< prependFfiHeader

emitModulePy
  :: GenerateConfig
  -> Maybe { session :: ModuleCache.CacheSession, preloaded :: ModuleCache.PreloadedBuild }
  -> Boolean
  -> Boolean
  -> PyModule
  -> Maybe String
  -> Effect { modularPy :: Maybe String, modularSha :: String, bundleBlock :: Maybe String }
emitModulePy cfg mbCache emitModular emitBundle pyMod mbForeignSrc = do
  let modName = pyMod.name
  let name = unwrap modName
  modularPair <-
    if not emitModular then pure { py: Nothing, sha: "" }
    else do
      let pkgDir = joinPath cfg.options.outputDir RN.packageDir
      let pyCode = printModularModule pyMod (isJust mbForeignSrc)
      let pySha = Bin.sha256Utf8 pyCode
      Profile.measureEffect cfg.profile "py.write" name do
        mkdirAndWriteIfChanged pkgDir (joinPath pkgDir (mangleModuleName modName <> ".py")) pyCode
        for_ mbCache \c ->
          ModuleCache.recordDiskStat c.session c.preloaded
            (RN.packageDir <> "/" <> mangleModuleName modName <> ".py")
            pySha
        for_ mbForeignSrc \fSrc -> do
          let ffiText = prependFfiHeader fSrc
          mkdirAndWriteIfChanged pkgDir
            (joinPath pkgDir (mangleForeignModuleName modName <> ".py"))
            ffiText
          for_ mbCache \c ->
            ModuleCache.recordDiskStat c.session c.preloaded
              (RN.packageDir <> "/" <> mangleForeignModuleName modName <> ".py")
              (Bin.sha256Utf8 ffiText)
      pure { py: Just pyCode, sha: pySha }
  let
    bundleBlock =
      if emitBundle then Just (printBundleBlock pyMod mbForeignSrc)
      else Nothing
  pure { modularPy: modularPair.py, modularSha: modularPair.sha, bundleBlock }

restoreModularPy
  :: GenerateConfig
  -> ModuleCache.CacheSession
  -> ModuleCache.PreloadedBuild
  -> ModuleCache.LoadedEntry
  -> { modularPy :: Maybe String, bundleBlock :: Maybe String }
  -> Effect Unit
restoreModularPy cfg session preloaded entry cachedPy = do
  let mn = ModuleName entry.name
  let pkgDir = joinPath cfg.options.outputDir RN.packageDir
  case cachedPy.modularPy of
    Just code -> do
      let rel = RN.packageDir <> "/" <> mangleModuleName mn <> ".py"
      let sha = if entry.meta.modularSha /= "" then entry.meta.modularSha else Bin.sha256Utf8 code
      Profile.measureEffect cfg.profile "py.write" entry.name do
        mkdirAndWriteIfChanged pkgDir (joinPath pkgDir (mangleModuleName mn <> ".py")) code
        ModuleCache.recordDiskStat session preloaded rel sha
    Nothing -> throwException (error ("Incomplete cached Python for " <> entry.name))
  for_ (Map.lookup mn cfg.foreignMap) \fSrc -> do
    let ffiText = prependFfiHeader fSrc
    let rel = RN.packageDir <> "/" <> mangleForeignModuleName mn <> ".py"
    let sha = if entry.meta.foreignSha /= "" then entry.meta.foreignSha else Bin.sha256Utf8 ffiText
    mkdirAndWriteIfChanged pkgDir (joinPath pkgDir (mangleForeignModuleName mn <> ".py")) ffiText
    ModuleCache.recordDiskStat session preloaded rel sha

emitSharedOutputs
  :: Profile.Profile
  -> Options
  -> Array String
  -> Boolean
  -> Boolean
  -> Array ModuleOutcome
  -> Effect Unit
emitSharedOutputs profile opts targetMains emitModular emitBundle outcomes = do
  let allHelpers = foldl (\acc o -> Set.union acc o.runtimeHelpers) Set.empty outcomes
  let runtimeCode = printRuntime allHelpers
  when emitModular do
    let pkgDir = joinPath opts.outputDir RN.packageDir
    Profile.measureEffect profile "py.write" "_ps/runtime.py" do
      mkdirAndWriteIfChanged pkgDir (joinPath pkgDir "__init__.py") ""
      mkdirAndWriteIfChanged pkgDir (joinPath pkgDir RN.runtimeModuleFile) runtimeCode
    for_ targetMains \mainName -> do
      let mainDir = joinPath opts.outputDir mainName
      let entry = printEntrypoint mainName
      Profile.measureEffect profile "py.write" mainName do
        mkdirAndWriteIfChanged mainDir (joinPath mainDir "main.py") entry
  when emitBundle do
    let blocks = Array.mapMaybe _.bundleBlock outcomes
    let fullRt = printRuntime Set.empty
    for_ targetMains \mainName -> do
      let mainDir = joinPath opts.outputDir mainName
      let bundle = printBundleFromBlocks (ModuleName mainName) fullRt blocks
      Profile.measureEffect profile "py.bundle" mainName do
        mkdirAndWriteIfChanged mainDir (joinPath mainDir "main.bundle.py") bundle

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

makeBuildOptions
  :: GenerateConfig
  -> (BuildEnv -> Module Ann -> BackendModule -> OptimizationSteps -> Aff Unit)
  -> BuildOptions Aff
makeBuildOptions cfg onCodegen =
  { foreignSemantics: pyForeignSemantics
  , directives: cfg.directives
  , traceIdents: Set.empty
  , rewriteLimit: cfg.options.rewriteLimit
  , analyzeCustom: \_ _ -> Nothing
  , onCodegenModule: onCodegen
  , onPrepareModule: \_ m -> pure m
  , onSkipModule: \_ _ -> pure Nothing
  }
