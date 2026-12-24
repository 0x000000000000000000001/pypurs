-- | Foreground `--watch` rebuild loop for `.purs` and `.py` source files.
module Main.Watch
  ( runWatch
  ) where

import Prelude

import Data.Array as Array
import Data.Either (Either(..))
import Data.Maybe (Maybe(..))
import Data.String.CodeUnits as SCU
import Effect (Effect)
import Effect.Aff (Aff, attempt)
import Effect.Class (liftEffect)
import Effect.Console as Console
import Effect.Exception (message)
import Main.Options (Options)
import Pypurs.Budget as Budget
import Pypurs.Build.Watch (waitForSourceChange)
import Pypurs.Frontend.MuHost as Host
import Pypurs.Frontend.Path (dedupPreserve)
import Pypurs.Frontend.SpagoSources (discoverSpagoProject)

runWatch :: Options -> Aff Unit -> Aff Unit
runWatch options runOnce = loop
  where
  loop = do
    res <- attempt runOnce
    case res of
      Right _ ->
        when (not options.quiet)
          $ liftEffect
          $ Console.error "[pypurs] watch: build succeeded, waiting for changes..."
      Left err ->
        liftEffect $ Console.error ("[pypurs] error: " <> message err)
    watched <- liftEffect (collectWatchedFiles options)
    changed <- waitForSourceChange watched Budget.maxWatchPollMs
    when changed loop

collectWatchedFiles :: Options -> Effect (Array String)
collectWatchedFiles options = do
  spagoFiles <-
    if options.spagoMode || Array.null options.sources then do
      res <- discoverSpagoProject
        { includeTests: options.spagoTest
        , packageName: options.spagoPackage
        , workspaceDir: "."
        }
      pure case res of
        Right proj -> proj.files
        Left _ -> []
    else pure []
  explicitFiles <-
    if Array.null options.sources then pure []
    else Host.expandGlobs options.sources
  let
    pursFiles = dedupPreserve (spagoFiles <> explicitFiles)
    pySiblings = Array.mapMaybe toPySibling pursFiles
  pure (dedupPreserve ([ "spago.yaml", "spago.lock" ] <> pursFiles <> pySiblings))

toPySibling :: String -> Maybe String
toPySibling p =
  let
    n = SCU.length p
  in
    if n > 5 && SCU.drop (n - 5) p == ".purs" then Just (SCU.take (n - 5) p <> ".py")
    else Nothing
