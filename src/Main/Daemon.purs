-- | Persistent Unix-socket build daemon orchestration (`pypurs daemon` and
-- | `pypurs --daemon`). Keeps warm in-memory workspace snapshots, Spago project
-- | discovery, and WarmMuCache across builds with byte-exact CLI parity.
module Main.Daemon
  ( runDaemonCommand
  , runViaDaemonClient
  ) where

import Prelude

import Data.Array as Array
import Data.Either (Either(..))
import Data.Int as Int
import Data.Map (Map)
import Data.Map as Map
import Data.Maybe (Maybe(..))
import Data.String.CodeUnits as SCU
import Effect (Effect)
import Effect.Console as Console
import Effect.Ref (Ref)
import Effect.Ref as Ref
import Main.Daemon.Snapshot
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
  )
import Main.Options (Options)
import Main.Options as Options
import Mu.Api (emptyWarmMuCache)
import Pypurs.Build.Daemon as Ffi
import Pypurs.Build.Metrics as Metrics
import Pypurs.Build.StubCache as StubCache
import Pypurs.Frontend.MuHost as Host
import Pypurs.Frontend.MuHost.Fs as HostFs
import Pypurs.Frontend.Path (joinPath)
import PureScript.Backend.Optimizer.Cache (beginPurmetaBuild)

type BuildRunner = Maybe WarmBackendRef -> Options -> Effect Int

-- | Client fast-path for `pypurs --daemon ...`: strips daemon flags,
-- | auto-starts the daemon if needed, streams stdout/stderr, and signals
-- | whether the caller must fall back to a local in-process build.
runViaDaemonClient
  :: Maybe String -> Array String -> Effect { fallback :: Boolean, exitCode :: Int }
runViaDaemonClient mbSocket rawArgs
  | not Ffi.isDaemonSupported = pure { fallback: true, exitCode: 0 }
  | otherwise = do
      sockPath <- resolveSocket mbSocket
      Ffi.daemonClientBuild sockPath (stripDaemonFlags rawArgs)

-- | Dispatch `pypurs daemon <start|stop|status|serve> [--socket <path>]`.
runDaemonCommand :: Effect Unit -> BuildRunner -> Array String -> Effect Unit
runDaemonCommand exitFailure runBuild rawTail =
  if not Ffi.isDaemonSupported then do
    Console.error "[pypurs] error: persistent daemon mode requires the native pypurs-native binary"
    exitFailure
  else case parseDaemonSubcommand (Options.expandArgs rawTail) of
    Left err -> do
      Console.error ("[pypurs] error: " <> err)
      exitFailure
    Right cmd -> do
      sockPath <- resolveSocket cmd.socket
      dispatchAction exitFailure runBuild sockPath cmd.action

dispatchAction :: Effect Unit -> BuildRunner -> String -> String -> Effect Unit
dispatchAction exitFailure runBuild sockPath = case _ of
  "start" -> do
    res <- Ffi.daemonStart sockPath
    if res.ok then Console.log res.message
    else Console.error ("[pypurs] error: " <> res.message) *> exitFailure
  "stop" -> do
    res <- Ffi.daemonStop sockPath
    if res.ok then Console.log res.message
    else Console.error ("[pypurs] error: " <> res.message) *> exitFailure
  "status" -> do
    res <- Ffi.daemonStatus sockPath
    Console.log res.message
    when (not res.running) exitFailure
  "serve" ->
    runServe exitFailure runBuild sockPath
  other -> do
    Console.error ("[pypurs] error: unknown daemon action: " <> other)
    exitFailure

runServe :: Effect Unit -> BuildRunner -> String -> Effect Unit
runServe exitFailure runBuild sockPath = do
  Ffi.exitProcessArena
  bindRes <- Ffi.daemonBind sockPath
  if not bindRes.ok then do
    Console.error ("[pypurs] error: " <> bindRes.error)
    exitFailure
  else do
    cacheRef <- Ref.new (Map.empty :: Map String CachedWorkspace)
    warmRef <- Ref.new (Map.empty :: Map String WarmWorkspaceEntry)
    tickRef <- Ref.new 0
    serveLoop bindRes.server cacheRef warmRef tickRef runBuild

serveLoop
  :: Ffi.DaemonServer
  -> Ref (Map String CachedWorkspace)
  -> Ref (Map String WarmWorkspaceEntry)
  -> Ref Int
  -> BuildRunner
  -> Effect Unit
serveLoop server cacheRef warmRef tickRef runBuild = do
  req <- Ffi.daemonAccept server
  case req.kind of
    "eof" ->
      Ffi.daemonCloseServer server
    "stop" -> do
      Ffi.daemonReplyStop req.conn
      Ffi.daemonCloseServer server
    "status" -> do
      wsCount <- Map.size <$> Ref.read cacheRef
      Ffi.daemonReplyStatus req.conn server wsCount
      serveLoop server cacheRef warmRef tickRef runBuild
    "build" -> do
      reply <- handleBuildRequest cacheRef warmRef tickRef runBuild req.cwd req.args
      Ffi.daemonReplyBuild req.conn reply.exitCode reply.stdout reply.stderr
      beginPurmetaBuild
      serveLoop server cacheRef warmRef tickRef runBuild
    _ ->
      serveLoop server cacheRef warmRef tickRef runBuild

handleBuildRequest
  :: Ref (Map String CachedWorkspace)
  -> Ref (Map String WarmWorkspaceEntry)
  -> Ref Int
  -> BuildRunner
  -> String
  -> Array String
  -> Effect Ffi.CaptureResult
handleBuildRequest cacheRef warmRef tickRef runBuild cwd rawArgs = do
  t0 <- Metrics.now
  case Options.parseOptions (Options.expandArgs rawArgs) of
    Left err ->
      pure { exitCode: 1, stdout: "", stderr: "[pypurs] error: " <> err <> "\n" }
    Right options -> do
      let
        absOut = resolveAgainst cwd options.outputDir
        outScopeKey = cwd <> "\x00" <> absOut
        bKey = buildKey cwd absOut options
        eligibleNoOp =
          not options.forceBuild
            && not options.noCache
            && not options.fromCoreFn
            && not options.profileBuild
            && not options.verbose
      mbPrev <-
        if options.noCache || options.fromCoreFn then pure Nothing
        else Map.lookup bKey <$> Ref.read cacheRef
      hitOk <- checkNoOpHit eligibleNoOp mbPrev
      case mbPrev of
        Just entry | hitOk ->
          serveNoOpHit cacheRef warmRef tickRef t0 options bKey outScopeKey entry
        _ ->
          executeFreshBuild cacheRef warmRef tickRef runBuild cwd absOut outScopeKey bKey options
            mbPrev

checkNoOpHit :: Boolean -> Maybe CachedWorkspace -> Effect Boolean
checkNoOpHit eligibleNoOp = case _ of
  Just entry | eligibleNoOp -> do
    curStats <- HostFs.statFilesPar entry.watchedPaths
    pure (statsMatch entry.watchedStats curStats)
  _ -> pure false

serveNoOpHit
  :: Ref (Map String CachedWorkspace)
  -> Ref (Map String WarmWorkspaceEntry)
  -> Ref Int
  -> Number
  -> Options
  -> String
  -> String
  -> CachedWorkspace
  -> Effect Ffi.CaptureResult
serveNoOpHit cacheRef warmRef tickRef t0 options bKey outScopeKey entry = do
  tick <- Ref.modify (_ + 1) tickRef
  Ref.modify_ (Map.insert bKey (entry { lastUsed = tick })) cacheRef
  Ref.modify_
    ( \wm -> case Map.lookup outScopeKey wm of
        Just w -> Map.insert outScopeKey (w { lastUsed = tick }) wm
        Nothing -> wm
    )
    warmRef
  t1 <- Metrics.now
  let
    timingLine =
      if options.quiet then ""
      else "[pypurs] backend total: " <> show (Int.round (t1 - t0)) <> " ms\n"
  pure
    { exitCode: 0
    , stdout: entry.cachedStdout
    , stderr: entry.cachedStderr <> timingLine
    }

executeFreshBuild
  :: Ref (Map String CachedWorkspace)
  -> Ref (Map String WarmWorkspaceEntry)
  -> Ref Int
  -> BuildRunner
  -> String
  -> String
  -> String
  -> String
  -> Options
  -> Maybe CachedWorkspace
  -> Effect Ffi.CaptureResult
executeFreshBuild cacheRef warmRef tickRef runBuild cwd absOut outScopeKey bKey options mbPrev = do
  let manifestPath = joinPath (joinPath absOut ".mu-cache") "manifest.txt"
  manifestExists <- Host.fileExists manifestPath
  canReusePaths <- case mbPrev of
    Just prev
      | manifestExists && not options.forceBuild && not (Array.null prev.structPaths) -> do
          curStruct <- HostFs.statFilesPar prev.structPaths
          pure (statsMatch prev.structStats curStruct)
    _ -> pure false
  Ref.modify_ (evictOutScope outScopeKey) cacheRef
  warmMap <- Ref.read warmRef
  reqWarmRef <- initWarmRef warmMap absOut outScopeKey options manifestExists mbPrev canReusePaths
  captured <- Ffi.runCapturedInDirImpl cwd (\_ -> runBuild reqWarmRef options)
  when (captured.exitCode == 0 && not options.noCache && not options.fromCoreFn) $
    recordSuccessfulBuild cacheRef warmRef tickRef cwd absOut outScopeKey bKey options mbPrev
      canReusePaths
      reqWarmRef
      captured
  pure captured

initWarmRef
  :: Map String WarmWorkspaceEntry
  -> String
  -> String
  -> Options
  -> Boolean
  -> Maybe CachedWorkspace
  -> Boolean
  -> Effect (Maybe WarmBackendRef)
initWarmRef warmMap absOut outScopeKey options manifestExists mbPrev canReusePaths =
  if options.noCache || options.fromCoreFn then pure Nothing
  else do
    let resetWarm = options.forceBuild || not manifestExists
    hasMetaIdx <- Host.fileExists (joinPath (joinPath absOut ".pypurs-cache") "meta-index-v1.bin")
    hasStubs <- Host.fileExists (joinPath (joinPath absOut ".mu-cache") StubCache.stubCacheFileName)
    let
      mbEntry = Map.lookup outScopeKey warmMap
      initWarm =
        if resetWarm then emptyWarmMuCache
        else case mbEntry of
          Just e -> e.cache
          Nothing -> emptyWarmMuCache
      initStubs =
        if resetWarm then Map.empty
        else case mbEntry of
          Just e | hasStubs -> e.stubs
          _ -> Map.empty
      initMetas =
        if resetWarm then Map.empty
        else case mbEntry of
          Just e | hasMetaIdx -> e.metas
          _ -> Map.empty
      initProj = case mbPrev of
        Just prev | canReusePaths -> prev.cachedProject
        _ -> Nothing
    mu <- Ref.new { muCache: Just initWarm, project: initProj }
    stubs <- Ref.new initStubs
    metas <- Ref.new initMetas
    pure (Just { mu, stubs, metas })

recordSuccessfulBuild
  :: Ref (Map String CachedWorkspace)
  -> Ref (Map String WarmWorkspaceEntry)
  -> Ref Int
  -> String
  -> String
  -> String
  -> String
  -> Options
  -> Maybe CachedWorkspace
  -> Boolean
  -> Maybe WarmBackendRef
  -> Ffi.CaptureResult
  -> Effect Unit
recordSuccessfulBuild
  cacheRef
  warmRef
  tickRef
  cwd
  absOut
  outScopeKey
  bKey
  options
  mbPrev
  canReusePaths
  reqWarmRef
  captured = do
  tick <- Ref.modify (_ + 1) tickRef
  warmOut <- case reqWarmRef of
    Just r -> do
      ws <- Ref.read r.mu
      nextStubs <- Ref.read r.stubs
      nextMetas <- Ref.read r.metas
      case ws.muCache of
        Just updated ->
          Ref.modify_
            ( enforceLruCap maxCachedWorkspaces <<< Map.insert outScopeKey
                { cache: updated, stubs: nextStubs, metas: nextMetas, lastUsed: tick }
            )
            warmRef
        Nothing -> pure unit
      pure { proj: ws.project, modKeys: map (map _.modKey <<< _.manifestEntries) ws.muCache }
    Nothing -> pure { proj: Nothing, modKeys: Nothing }
  mbSnapshot <- case mbPrev, warmOut.modKeys of
    Just prev, Just newKeys | canReusePaths && newKeys == prev.modKeys -> do
      newStats <- HostFs.statFilesPar prev.watchedPaths
      pure $ Just
        ( prev
            { watchedStats = newStats
            , cachedProject = warmOut.proj
            , cachedStdout = captured.stdout
            , cachedStderr = stripTimingFooter captured.stderr
            , lastUsed = tick
            }
        )
    _, _ -> snapshotWorkspace cwd absOut options warmOut.proj tick captured
  case mbSnapshot of
    Just entry ->
      Ref.modify_ (enforceLruCap maxCachedWorkspaces <<< Map.insert bKey entry) cacheRef
    Nothing -> pure unit

resolveSocket :: Maybe String -> Effect String
resolveSocket = case _ of
  Just s | s /= "" -> pure s
  _ -> Ffi.defaultSocketPath

parseDaemonSubcommand :: Array String -> Either String { action :: String, socket :: Maybe String }
parseDaemonSubcommand args = case Array.uncons args of
  Nothing -> Left "missing daemon action (expected: start, stop, status)"
  Just { head: action, tail } -> do
    sock <- parseFlags 0 Nothing tail
    pure { action, socket: sock }
  where
  parseFlags i sock arr
    | i >= Array.length arr = Right sock
    | otherwise = case Array.index arr i of
        Nothing -> Right sock
        Just "--socket" -> case Array.index arr (i + 1) of
          Just v | v /= "" -> parseFlags (i + 2) (Just v) arr
          _ -> Left "Missing value for --socket"
        Just other -> Left ("Unknown daemon option: " <> other)

stripDaemonFlags :: Array String -> Array String
stripDaemonFlags args = go 0 []
  where
  n = Array.length args
  go i acc
    | i >= n = acc
    | otherwise = case Array.index args i of
        Nothing -> acc
        Just "--daemon" -> go (i + 1) acc
        Just "--no-daemon" -> go (i + 1) acc
        Just "--socket" -> go (i + 2) acc
        Just a | SCU.take 9 a == "--socket=" -> go (i + 1) acc
        Just a -> go (i + 1) (Array.snoc acc a)
