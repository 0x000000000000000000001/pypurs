-- | Thread-safe lazy `mu` cache materializer for on-demand CoreFn restoration.
module Pypurs.Frontend.Materialize
  ( Materializer
  , makeMaterializer
  , mergeConvertedModules
  ) where

import Prelude

import Data.Array as Array
import Data.Either (Either(..))
import Data.Foldable (foldl)
import Data.Map (Map)
import Data.Map as Map
import Data.Maybe (Maybe(..))
import Data.Tuple (Tuple(..))
import Effect (Effect)
import Effect.Aff (Aff, throwError)
import Effect.Class (liftEffect)
import Effect.Exception (error)
import Effect.Ref as Ref
import Mu.Api as Mu
import Pypurs.Frontend.MuBridge (muModuleToCoreFn)
import Pypurs.Frontend.MuHost as Host
import PureScript.Backend.Optimizer.CoreFn (Ann, Module)

type Materializer =
  { materializeKeys :: Array String -> Aff (Map String (Module Ann))
  , materializeOne :: String -> Effect (Either String (Module Ann))
  }

makeMaterializer
  :: Mu.CompileOptions
  -> Map String String
  -> Map String (Module Ann)
  -> Effect Materializer
makeMaterializer muOpts entryPaths initialCompiled = do
  lock <- Host.newMuLock
  sessionRef <- Ref.new (Nothing :: Maybe Mu.CacheSession)
  loadedRef <- Ref.new initialCompiled
  let
    ensureSession = Ref.read sessionRef >>= case _ of
      Just s -> pure (Right s)
      Nothing -> Mu.openCacheSessionWithHost Host.muHost muOpts >>= case _ of
        Left err -> pure (Left err)
        Right s -> Ref.write (Just s) sessionRef *> pure (Right s)

    materializeBatchSync keys = Host.withMuLock lock \_ -> do
      cur <- Ref.read loadedRef
      let missing = Array.filter (\k -> not (Map.member k cur)) keys
      if Array.null missing then pure (Right cur)
      else ensureSession >>= case _ of
        Left err -> pure (Left err)
        Right sess -> Mu.materializeFromSessionWithHost Host.muHost sess missing Map.empty >>=
          case _ of
            Left errs ->
              pure
                ( Left
                    ("mu cache materialization failed: " <> show (Array.length errs) <> " error(s)")
                )
            Right res -> do
              Ref.write (Just res.session) sessionRef
              let updated = mergeConvertedModules cur res.modules
              Ref.write updated loadedRef
              pure (Right updated)

    materializeKeys keys =
      if Array.null keys then pure Map.empty
      else liftEffect (materializeBatchSync keys) >>= case _ of
        Left err -> throwError (error err)
        Right m -> pure m

    materializeOne name =
      materializeOneParallel lock sessionRef loadedRef ensureSession materializeBatchSync entryPaths
        name
  pure { materializeKeys, materializeOne }

materializeOneParallel
  :: Host.MuLock
  -> Ref.Ref (Maybe Mu.CacheSession)
  -> Ref.Ref (Map String (Module Ann))
  -> Effect (Either String Mu.CacheSession)
  -> (Array String -> Effect (Either String (Map String (Module Ann))))
  -> Map String String
  -> String
  -> Effect (Either String (Module Ann))
materializeOneParallel lock sessionRef loadedRef ensureSession materializeBatchSync entryPaths name =
  do
    cached <- Host.withMuLock lock \_ -> Map.lookup name <$> Ref.read loadedRef
    case cached of
      Just mod -> pure (Right mod)
      Nothing -> case Map.lookup name entryPaths of
        Nothing ->
          materializeBatchSync [ name ] >>= case _ of
            Left err -> pure (Left err)
            Right m -> pure case Map.lookup name m of
              Just mod -> Right mod
              Nothing -> Left ("mu cache did not materialize module: " <> name)
        Just sourcePath ->
          materializeFromSource lock sessionRef loadedRef ensureSession name sourcePath

materializeFromSource
  :: Host.MuLock
  -> Ref.Ref (Maybe Mu.CacheSession)
  -> Ref.Ref (Map String (Module Ann))
  -> Effect (Either String Mu.CacheSession)
  -> String
  -> String
  -> Effect (Either String (Module Ann))
materializeFromSource lock sessionRef loadedRef ensureSession name sourcePath = do
  fileRes <- Host.readTextFile sourcePath
  if not fileRes.ok then
    pure (Left ("mu: failed to read " <> sourcePath <> ": " <> fileRes.error))
  else case Mu.parseMaterializeSourceWithHost Host.muHost sourcePath fileRes.value of
    Left errs ->
      pure (Left ("mu cache parse failed: " <> show (Array.length errs) <> " error(s)"))
    Right parsed -> do
      ePrep <- Host.withMuLock lock \_ ->
        ensureSession >>= case _ of
          Left err -> pure (Left err)
          Right sess ->
            Mu.prepareMaterializeFromSessionWithHost Host.muHost sess [ parsed ] >>= case _ of
              Left errs ->
                pure
                  ( Left
                      ( "mu cache session prepare failed: " <> show (Array.length errs) <>
                          " error(s)"
                      )
                  )
              Right res -> do
                Ref.write (Just res.session) sessionRef
                pure (Right res.env)
      case ePrep of
        Left err -> pure (Left err)
        Right env -> case Mu.compilePreparedSourceWithHost Host.muHost env parsed of
          Left errs ->
            pure
              ( Left
                  ("mu cache materialization failed: " <> show (Array.length errs) <> " error(s)")
              )
          Right compiled -> do
            let mod = muModuleToCoreFn compiled.coreModule
            Host.withMuLock lock \_ -> Ref.modify_ (Map.insert name mod) loadedRef
            pure (Right mod)

mergeConvertedModules
  :: Map String (Module Ann) -> Array Mu.CompiledModuleMem -> Map String (Module Ann)
mergeConvertedModules initial modules =
  let
    pairs = Host.parMap (\m -> Tuple m.modKey (muModuleToCoreFn m.coreModule)) modules
  in
    foldl (\acc (Tuple key value) -> Map.insert key value acc) initial pairs
