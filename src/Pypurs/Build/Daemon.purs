-- | Low-level Unix-socket persistent daemon FFI bindings for pypurs.
-- | Native Rust builds provide Unix-socket IPC, detached auto-start, idle
-- | shutdown, and signal cleanup; Node.js JS host falls back to local builds.
module Pypurs.Build.Daemon
  ( BindServerResult
  , CaptureResult
  , ClientBuildResult
  , DaemonConn
  , DaemonLatch
  , DaemonReq
  , DaemonServer
  , LatchResult
  , StartResult
  , StatusResult
  , StopResult
  , currentWorkingDir
  , daemonAccept
  , daemonBind
  , daemonClientBuild
  , daemonCloseServer
  , daemonEnvEnabled
  , daemonReplyBuild
  , daemonReplyStatus
  , daemonReplyStop
  , daemonStart
  , daemonStatus
  , daemonStop
  , defaultSocketPath
  , exitProcessArena
  , exitWithCode
  , isDaemonSupported
  , isInteractiveStderr
  , newLatch
  , runAffSync
  , runCapturedInDirImpl
  , signalLatch
  , waitLatch
  ) where

import Prelude

import Data.Either (Either(..))
import Effect (Effect)
import Effect.Aff (Aff, runAff_)
import Effect.Exception (message)

foreign import data DaemonServer :: Type
foreign import data DaemonConn :: Type
foreign import data DaemonLatch :: Type

type StartResult =
  { ok :: Boolean
  , alreadyRunning :: Boolean
  , message :: String
  }

type StopResult =
  { ok :: Boolean
  , wasRunning :: Boolean
  , message :: String
  }

type StatusResult =
  { running :: Boolean
  , message :: String
  }

type ClientBuildResult =
  { fallback :: Boolean
  , exitCode :: Int
  }

type BindServerResult =
  { ok :: Boolean
  , error :: String
  , server :: DaemonServer
  }

type DaemonReq =
  { kind :: String
  , cwd :: String
  , args :: Array String
  , conn :: DaemonConn
  }

type CaptureResult =
  { exitCode :: Int
  , stdout :: String
  , stderr :: String
  }

type LatchResult =
  { ok :: Boolean
  , error :: String
  }

foreign import isDaemonSupported :: Boolean
foreign import daemonEnvEnabled :: Effect Boolean
foreign import isInteractiveStderr :: Effect Boolean
foreign import exitProcessArena :: Effect Unit
foreign import currentWorkingDir :: Effect String
foreign import defaultSocketPath :: Effect String
foreign import daemonStart :: String -> Effect StartResult
foreign import daemonStop :: String -> Effect StopResult
foreign import daemonStatus :: String -> Effect StatusResult
foreign import daemonClientBuild :: String -> Array String -> Effect ClientBuildResult
foreign import daemonBind :: String -> Effect BindServerResult
foreign import daemonAccept :: DaemonServer -> Effect DaemonReq
foreign import daemonReplyStatus :: DaemonConn -> DaemonServer -> Int -> Effect Unit
foreign import daemonReplyStop :: DaemonConn -> Effect Unit
foreign import daemonReplyBuild :: DaemonConn -> Int -> String -> String -> Effect Unit
foreign import daemonCloseServer :: DaemonServer -> Effect Unit
foreign import runCapturedInDirImpl :: String -> (Unit -> Effect Int) -> Effect CaptureResult
foreign import newLatch :: Effect DaemonLatch
foreign import signalLatch :: DaemonLatch -> Boolean -> String -> Effect Unit
foreign import waitLatch :: DaemonLatch -> Effect LatchResult
foreign import exitWithCode :: Int -> Effect Unit

-- | Block synchronously on an `Aff Unit` inside the daemon worker loop.
runAffSync :: Aff Unit -> Effect (Either String Unit)
runAffSync aff = do
  latch <- newLatch
  runAff_
    ( case _ of
        Right _ -> signalLatch latch false ""
        Left err -> signalLatch latch true (message err)
    )
    aff
  res <- waitLatch latch
  pure (if res.ok then Right unit else Left res.error)
