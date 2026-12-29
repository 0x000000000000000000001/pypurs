-- | Workspace snapshot, build key, LRU eviction, and stat matching helpers
-- | for the persistent pypurs build daemon.
module Main.Daemon.Snapshot
  ( CachedWorkspace
  , WarmBackendRef
  , WarmWorkspaceEntry
  , buildKey
  , enforceLruCap
  , evictOutScope
  , maxCachedWorkspaces
  , resolveAgainst
  , snapshotWorkspace
  , statsMatch
  , stripTimingFooter
  ) where

import Prelude

import Data.Array as Array
import Data.Either (Either(..))
import Data.Foldable (foldl)
import Data.Map (Map)
import Data.Map as Map
import Data.Maybe (Maybe(..), fromMaybe)
import Data.String as String
import Data.String.CodeUnits as SCU
import Data.String.Pattern (Pattern(..))
import Data.Tuple (Tuple(..))
import Effect (Effect)
import Effect.Ref (Ref)
import Main.Options (EmissionMode(..), Options)
import Mu.Api (StatItem, WarmMuCache)
import Mu.Module.Externs (decodeManifestWith)
import Pypurs.Build.CacheWire (CachedMeta)
import Pypurs.Build.Daemon (CaptureResult)
import Pypurs.Build.StubCache (ModuleStub)
import Pypurs.Frontend.Compile (DaemonWarmState)
import Pypurs.Frontend.MuHost as Host
import Pypurs.Frontend.MuHost.Fs as HostFs
import Pypurs.Frontend.Path (dedupPreserve, joinPath)
import Pypurs.Frontend.SpagoSources (SpagoProject)
import Pypurs.PyAst.Names (mangleModuleName)
import Pypurs.RuntimeNames as RN
import PureScript.Backend.Optimizer.CoreFn (ModuleName(..))

maxCachedWorkspaces :: Int
maxCachedWorkspaces = 4

type CachedWorkspace =
  { outScopeKey :: String
  , modKeys :: Array String
  , structPaths :: Array String
  , structStats :: Array StatItem
  , watchedPaths :: Array String
  , watchedStats :: Array StatItem
  , cachedProject :: Maybe SpagoProject
  , cachedStdout :: String
  , cachedStderr :: String
  , lastUsed :: Int
  }

type WarmWorkspaceEntry =
  { cache :: WarmMuCache
  , stubs :: Map String ModuleStub
  , metas :: Map String CachedMeta
  , lastUsed :: Int
  }

type WarmBackendRef =
  { mu :: Ref DaemonWarmState
  , stubs :: Ref (Map String ModuleStub)
  , metas :: Ref (Map String CachedMeta)
  }

snapshotWorkspace
  :: String
  -> String
  -> Options
  -> Maybe SpagoProject
  -> Int
  -> CaptureResult
  -> Effect (Maybe CachedWorkspace)
snapshotWorkspace cwd absOut options mbProj tick captured = do
  let manifestPath = joinPath (joinPath absOut ".mu-cache") "manifest.txt"
  mRes <- Host.readTextFile manifestPath
  if not mRes.ok then pure Nothing
  else case decodeManifestWith Host.muHost.perf mRes.value of
    Left _ -> pure Nothing
    Right entries ->
      if Array.null entries then pure Nothing
      else buildSnapshot cwd absOut manifestPath options mbProj tick captured entries

buildSnapshot
  :: forall r
   . String
  -> String
  -> String
  -> Options
  -> Maybe SpagoProject
  -> Int
  -> CaptureResult
  -> Array { modKey :: String, sourcePath :: String | r }
  -> Effect (Maybe CachedWorkspace)
buildSnapshot cwd absOut manifestPath options mbProj tick captured entries = do
  let
    useSpago = options.spagoMode || Array.null options.sources
    manifestFiles =
      if useSpago then [ resolveAgainst cwd "spago.yaml", resolveAgainst cwd "spago.lock" ]
      else []
    pursPaths = map (\e -> resolveAgainst cwd e.sourcePath) entries
    localDirs = collectLocalWatchPaths cwd useSpago options.spagoTest options.sources mbProj
      pursPaths
    compCandidates = Array.mapMaybe pursToPyPath pursPaths
  compStats <-
    if Array.null compCandidates then pure []
    else HostFs.statFilesPar compCandidates
  let
    existingCompPy = Array.mapMaybe (\s -> if s.exists then Just s.path else Nothing) compStats
    ffiDirPaths = map (resolveAgainst cwd) (Array.filter (_ /= "") options.ffiDirs)
  ffiPyPaths <-
    if Array.null ffiDirPaths then pure []
    else Host.expandGlobs (map (\d -> joinPath d "**/*.py") ffiDirPaths)
  let
    ffiSubDirs = Array.concatMap (\d -> Array.concatMap (ancestorDirs d) ffiPyPaths) ffiDirPaths
    outVerify = outputVerifyPaths absOut manifestPath options entries
    structPaths = dedupPreserve
      (manifestFiles <> localDirs <> ffiDirPaths <> ffiSubDirs <> existingCompPy <> ffiPyPaths)
    watchedPaths = dedupPreserve (structPaths <> pursPaths <> outVerify)
  watchedStats <- HostFs.statFilesPar watchedPaths
  let structStats = Array.take (Array.length structPaths) watchedStats
  pure $ Just
    { outScopeKey: cwd <> "\x00" <> absOut
    , modKeys: map _.modKey entries
    , structPaths
    , structStats
    , watchedPaths
    , watchedStats
    , cachedProject: mbProj
    , cachedStdout: captured.stdout
    , cachedStderr: stripTimingFooter captured.stderr
    , lastUsed: tick
    }

outputVerifyPaths
  :: forall r
   . String
  -> String
  -> Options
  -> Array { modKey :: String, sourcePath :: String | r }
  -> Array String
outputVerifyPaths absOut manifestPath options entries =
  let
    emitModular = options.emission /= EmitBundleOnly
    emitBundle = options.emission /= EmitModular
    pkgDir = joinPath absOut RN.packageDir
    modFile k = joinPath pkgDir (mangleModuleName (ModuleName k) <> ".py")
    modSamples =
      if not emitModular then []
      else
        [ joinPath pkgDir RN.runtimeModuleFile ] <> Array.catMaybes
          [ map (modFile <<< _.modKey) (Array.head entries)
          , map (modFile <<< _.modKey) (Array.last entries)
          ]
    mainVerify = case options.mainModule of
      Just m ->
        let
          mDir = joinPath absOut m
        in
          (if emitModular then [ joinPath mDir "main.py" ] else [])
            <> (if emitBundle then [ joinPath mDir "main.bundle.py" ] else [])
      Nothing -> []
    cacheIdx = joinPath (joinPath absOut ".pypurs-cache") "meta-index-v1.bin"
  in
    [ absOut, manifestPath, cacheIdx ] <> mainVerify <> modSamples

enforceLruCap
  :: forall r. Int -> Map String { lastUsed :: Int | r } -> Map String { lastUsed :: Int | r }
enforceLruCap cap cache =
  if Map.size cache <= cap then cache
  else case findOldest (Map.toUnfoldable cache :: Array (Tuple String { lastUsed :: Int | r })) of
    Nothing -> cache
    Just oldestKey -> enforceLruCap cap (Map.delete oldestKey cache)
  where
  findOldest entries =
    map _.key $ foldl
      ( \acc (Tuple k v) -> case acc of
          Nothing -> Just { key: k, used: v.lastUsed }
          Just best -> if v.lastUsed < best.used then Just { key: k, used: v.lastUsed } else acc
      )
      Nothing
      entries

evictOutScope :: String -> Map String CachedWorkspace -> Map String CachedWorkspace
evictOutScope scopeKey cache =
  foldl
    (\acc (Tuple k v) -> if v.outScopeKey == scopeKey then acc else Map.insert k v acc)
    Map.empty
    (Map.toUnfoldable cache :: Array (Tuple String CachedWorkspace))

statsMatch :: Array StatItem -> Array StatItem -> Boolean
statsMatch a b =
  Array.length a == Array.length b && go 0 (Array.length a)
  where
  go i n
    | i >= n = true
    | otherwise = case Array.index a i, Array.index b i of
        Just x, Just y ->
          x.exists == y.exists && x.mtimeNs == y.mtimeNs && x.size == y.size && go (i + 1) n
        _, _ -> false

stripTimingFooter :: String -> String
stripTimingFooter s =
  let
    lines = String.split (Pattern "\n") s
    filtered = Array.filter
      (\l -> not (SCU.take 23 l == "[pypurs] backend total:"))
      lines
    joined = String.joinWith "\n" filtered
  in
    if joined == "" || joined == "\n" then "" else joined

buildKey :: String -> String -> Options -> String
buildKey cwd absOut opts =
  String.joinWith "\x1f"
    [ cwd
    , absOut
    , if opts.devMode then "dev" else "rel"
    , case opts.emission of
        EmitModular -> "mod"
        EmitModularAndBundle -> "mod+bun"
        EmitBundleOnly -> "bun"
    , if opts.spagoMode then "sp1" else "sp0"
    , if opts.spagoTest then "st1" else "st0"
    , fromMaybe "" opts.spagoPackage
    , String.joinWith "\x1e" opts.sources
    , String.joinWith "\x1e" opts.ffiDirs
    , fromMaybe "" opts.mainModule
    , if opts.emitTcorefn then "tc1" else "tc0"
    , if opts.strictWarnings then "sw1" else "sw0"
    , String.joinWith "," (Array.sort opts.censorCodes)
    , if opts.jsonErrors then "je1" else "je0"
    , show opts.rewriteLimit
    ]

resolveAgainst :: String -> String -> String
resolveAgainst cwd p
  | SCU.take 1 p == "/" = p
  | p == "." || p == "" = cwd
  | SCU.take 2 p == "./" = joinPath cwd (SCU.drop 2 p)
  | otherwise = joinPath cwd p

parentDirOf :: String -> Maybe String
parentDirOf p = case String.lastIndexOf (Pattern "/") p of
  Nothing -> Nothing
  Just idx | idx <= 0 -> Nothing
  Just idx -> Just (SCU.take idx p)

isUnderRoot :: String -> String -> Boolean
isUnderRoot root path =
  let
    prefix = if SCU.takeRight 1 root == "/" then root else root <> "/"
  in
    SCU.take (SCU.length prefix) path == prefix

ancestorDirs :: String -> String -> Array String
ancestorDirs root path =
  if isUnderRoot root path then go path []
  else case parentDirOf path of
    Nothing -> []
    Just par -> [ par ]
  where
  go cur acc = case parentDirOf cur of
    Nothing -> acc
    Just par ->
      if par == root then
        if Array.null acc then [ par ] else acc
      else if isUnderRoot root par then
        go par (Array.snoc acc par)
      else
        Array.snoc acc par

globStaticRoot :: String -> String -> Maybe String
globStaticRoot cwd pat =
  let
    cut = foldl minMaybe Nothing
      [ String.indexOf (Pattern "*") pat
      , String.indexOf (Pattern "?") pat
      , String.indexOf (Pattern "[") pat
      ]
  in
    case cut of
      Nothing -> parentDirOf (resolveAgainst cwd pat)
      Just i ->
        let
          prefix = trimSlash (SCU.take i pat)
        in
          if prefix == "" then Just cwd else Just (resolveAgainst cwd prefix)
  where
  minMaybe Nothing x = x
  minMaybe x Nothing = x
  minMaybe (Just a) (Just b) = Just (min a b)

  trimSlash s =
    if SCU.length s > 1 && SCU.takeRight 1 s == "/" then trimSlash (SCU.dropRight 1 s)
    else s

collectLocalWatchPaths
  :: String
  -> Boolean
  -> Boolean
  -> Array String
  -> Maybe SpagoProject
  -> Array String
  -> Array String
collectLocalWatchPaths cwd useSpago spagoTest sources mbProj pursPaths =
  let
    globRoots = Array.mapMaybe (globStaticRoot cwd) sources
    pkgLocalDirs = case mbProj of
      Nothing -> []
      Just proj ->
        Array.mapMaybe
          (\d -> if isSpagoCachePath d then Nothing else Just (resolveAgainst cwd d))
          proj.packageDirs
    pkgWatch = Array.concatMap
      ( \d ->
          [ joinPath d "spago.yaml", joinPath d "src" ]
            <> (if spagoTest then [ joinPath d "test" ] else [])
            <> (if d == cwd then [] else ancestorDirs cwd d)
      )
      pkgLocalDirs
    defaultRoots =
      (if useSpago then [ resolveAgainst cwd "src" ] else [])
        <> (if spagoTest then [ resolveAgainst cwd "test" ] else [])
    localRoots = dedupPreserve (globRoots <> pkgLocalDirs)
    pursDirs = Array.concatMap
      ( \p ->
          if isSpagoCachePath p then []
          else
            ancestorDirs cwd p
              <> Array.concatMap (\r -> if isUnderRoot r p then ancestorDirs r p else []) localRoots
      )
      pursPaths
  in
    dedupPreserve (pursDirs <> defaultRoots <> globRoots <> pkgWatch)

isSpagoCachePath :: String -> Boolean
isSpagoCachePath p =
  String.contains (Pattern "/.spago/") p || SCU.take 7 p == ".spago/"

pursToPyPath :: String -> Maybe String
pursToPyPath p =
  if SCU.takeRight 5 p == ".purs" then Just (SCU.dropRight 5 p <> ".py")
  else Nothing
