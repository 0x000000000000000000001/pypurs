-- | Compile-time diagnostics for missing Python FFI files and idiomatic exports.
module Pypurs.Build.FfiDiagnostics
  ( FfiWarning
  , checkForeignModules
  , readProjectCensorCodes
  , reportWarnings
  , spagoPackageName
  ) where

import Prelude

import Data.Array as Array
import Data.Foldable (foldl, for_)
import Data.Map (Map)
import Data.Map as Map
import Data.Maybe (Maybe(..), fromMaybe)
import Data.Newtype (unwrap)
import Data.Set as Set
import Data.String as String
import Data.String.Pattern (Pattern(..), Replacement(..))
import Data.Tuple (Tuple(..))
import Effect (Effect)
import Effect.Aff (Aff, throwError)
import Effect.Class (liftEffect)
import Effect.Console as Console
import Effect.Exception (error)
import Pypurs.Build.Parallel as Parallel
import Pypurs.Foreign.Scan (scanPyFfi)
import Pypurs.Frontend.MuHost as MuHost
import Pypurs.Frontend.Path as Path
import Pypurs.Frontend.SpagoYaml (parseYamlCensorWarnings)
import PureScript.Backend.Optimizer.CoreFn (Ann, Ident(..), Module(..), ModuleName)

type FfiWarning =
  { code :: String
  , message :: String
  }

data MissingKind
  = SpagoJsPackage String String
  | LocalWarning FfiWarning
  | NoWarning

maxListedNames :: Int
maxListedNames = 6

formatNameList :: Array String -> String
formatNameList names =
  let
    shown = Array.take maxListedNames names
    extra = Array.length names - Array.length shown
    base = String.joinWith ", " shown
  in
    if extra > 0 then base <> ", +" <> show extra <> " more"
    else base

startsWithDigit :: String -> Boolean
startsWithDigit s =
  let
    c = String.take 1 s
  in
    c >= "0" && c <= "9"

stripPackageVersion :: String -> String
stripPackageVersion raw =
  let
    parts = String.split (Pattern "-") raw
    kept = Array.takeWhile (\seg -> not (startsWithDigit seg)) parts
  in
    if Array.null kept then raw
    else String.joinWith "-" kept

-- | Extract the Spago package name from a `.spago/p/<pkg>-<ver>/...` or
-- | `.spago/<pkg>/...` module path.
spagoPackageName :: String -> Maybe String
spagoPackageName rawPath =
  let
    normalized = String.replaceAll (Pattern "\\") (Replacement "/") rawPath
    segs = String.split (Pattern "/") normalized
  in
    case Array.findIndex (_ == ".spago") segs of
      Nothing -> Nothing
      Just idx -> case Array.index segs (idx + 1) of
        Just "p" -> map stripPackageVersion (Array.index segs (idx + 2))
        Just dir | dir /= "" -> Just (stripPackageVersion dir)
        _ -> Nothing

inspectMissingFile :: Module Ann -> Effect MissingKind
inspectMissingFile (Module m) =
  case String.stripSuffix (Pattern ".purs") m.path of
    Nothing -> pure NoWarning
    Just base -> do
      let
        modName = unwrap m.name
        jsPath = base <> ".js"
        pyPath = base <> ".py"
        foreignNames = map (\(Ident s) -> s) (Array.fromFoldable (Map.keys m.foreign))
      hasJs <- MuHost.fileExists jsPath
      if hasJs then
        case spagoPackageName m.path of
          Just pkg -> pure (SpagoJsPackage pkg modName)
          Nothing -> pure $ LocalWarning
            { code: "MissingPyFfiModule"
            , message: modName <> " declares foreign imports (" <> formatNameList foreignNames
                <> ") with JavaScript FFI at "
                <> jsPath
                <> " but no Python FFI file. Add "
                <> pyPath
                <> " beside "
                <> m.path
                <> "."
            }
      else do
        hasPurs <- MuHost.fileExists m.path
        if hasPurs then
          pure $ LocalWarning
            { code: "MissingPyFfiModule"
            , message: modName <> " declares foreign imports (" <> formatNameList foreignNames
                <> ") but "
                <> pyPath
                <> " was not found."
            }
        else pure NoWarning

inspectSourceExports :: Module Ann -> String -> Array FfiWarning
inspectSourceExports (Module m) pySource =
  let
    modName = unwrap m.name
    foreignNames = map (\(Ident s) -> s) (Array.fromFoldable (Map.keys m.foreign))
    info = scanPyFfi pySource
  in
    if String.trim pySource == "" then
      [ { code: "MissingPyFfiModule"
        , message: modName <> " declares foreign imports (" <> formatNameList foreignNames
            <> ") but its Python FFI file is empty."
        }
      ]
    else if info.isRaw then []
    else
      let
        missing = Array.filter (\ident -> not (Map.member ident info.exports)) foreignNames
        available = Array.fromFoldable (Map.keys info.exports)
        foundSummary =
          if Array.null available then "no top-level Python functions or constants found"
          else "found: " <> formatNameList available
      in
        map
          ( \ident ->
              { code: "MissingPyFfiExport"
              , message: modName <> "." <> ident
                  <> " is declared as a foreign import but not found in its Python FFI file ("
                  <> foundSummary
                  <> ")."
              }
          )
          missing

inspectModule
  :: Map ModuleName String
  -> Module Ann
  -> Effect { pkgMods :: Array (Tuple String String), warnings :: Array FfiWarning }
inspectModule foreignMap mod@(Module m)
  | Map.isEmpty m.foreign = pure { pkgMods: [], warnings: [] }
  | otherwise = case Map.lookup m.name foreignMap of
      Nothing -> do
        kind <- inspectMissingFile mod
        pure case kind of
          SpagoJsPackage pkg modName -> { pkgMods: [ Tuple pkg modName ], warnings: [] }
          LocalWarning w -> { pkgMods: [], warnings: [ w ] }
          NoWarning -> { pkgMods: [], warnings: [] }
      Just pySrc ->
        pure { pkgMods: [], warnings: inspectSourceExports mod pySrc }

groupPackageWarnings :: Array (Tuple String String) -> Array FfiWarning
groupPackageWarnings pairs =
  let
    grouped :: Map String (Array String)
    grouped = foldl
      ( \acc (Tuple pkg modName) -> Map.alter
          (\prev -> Just (Array.snoc (fromMaybe [] prev) modName))
          pkg
          acc
      )
      Map.empty
      pairs
    toWarning (Tuple pkg mods) =
      let
        uniqueMods = Array.nub mods
      in
        { code: "MissingPyFfiModule"
        , message: "package '" <> pkg <> "' uses JavaScript FFI (" <> formatNameList uniqueMods
            <> ") with no Python FFI files.\n  Hint: add its Python port (e.g. pypurs-"
            <> pkg
            <> ") under workspace.extraPackages in spago.yaml."
        }
  in
    map toWarning (Map.toUnfoldable grouped :: Array _)

checkForeignModules :: Map ModuleName String -> Array (Module Ann) -> Effect (Array FfiWarning)
checkForeignModules foreignMap mods = do
  jobs <- Parallel.defaultJobs
  results <- Parallel.parMapEffect jobs (inspectModule foreignMap) mods
  let
    pkgWarnings = groupPackageWarnings (Array.concatMap _.pkgMods results)
    localWarnings = Array.concatMap _.warnings results
  pure (pkgWarnings <> localWarnings)

-- | Read `package.build.censorProjectWarnings` from `spago.yaml` when present.
readProjectCensorCodes :: String -> Effect (Array String)
readProjectCensorCodes dir = do
  res <- MuHost.readTextFile (Path.joinPath dir "spago.yaml")
  pure if res.ok then parseYamlCensorWarnings res.value else []

formatWarning :: FfiWarning -> String
formatWarning w = "[pypurs] warning [" <> w.code <> "]: " <> w.message

reportWarnings
  :: { quiet :: Boolean, strictWarnings :: Boolean, censorCodes :: Array String }
  -> Array FfiWarning
  -> Aff Unit
reportWarnings opts warnings = do
  let
    censorSet = Set.fromFoldable opts.censorCodes
    active =
      if Set.member "all" censorSet then []
      else Array.filter (\w -> not (Set.member w.code censorSet)) warnings
  when (not opts.quiet)
    $ liftEffect
    $ for_ active \w -> Console.error (formatWarning w)
  when (opts.strictWarnings && not (Array.null active))
    $ throwError
    $ error
        ( "pypurs failed under --strict with " <> show (Array.length active) <>
            " FFI warning(s)"
        )
