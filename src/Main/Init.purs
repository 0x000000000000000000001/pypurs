-- | `pypurs init [dir] [--force]` zero-dependency starter project scaffolder.
module Main.Init
  ( runInit
  ) where

import Prelude

import Data.Array as Array
import Data.Either (Either(..))
import Data.Maybe (Maybe(..))
import Data.String as String
import Data.String.CodeUnits as SCU
import Effect (Effect)
import Effect.Console as Console
import Pypurs.Build.FileEmission (mkdirAndWriteIfChanged)
import Pypurs.Frontend.MuHost as Host
import Pypurs.Frontend.Path (joinPath)

runInit :: Effect Unit -> Array String -> Effect Unit
runInit exitFailure args = case parseInitArgs args of
  Left err -> do
    Console.error ("[pypurs] error: " <> err)
    exitFailure
  Right cfg -> do
    let
      dir = cfg.dir
      srcDir = joinPath dir "src"
      yamlPath = joinPath dir "spago.yaml"
      pursPath = joinPath srcDir "Main.purs"
      pyPath = joinPath srcDir "Main.py"
      gitignorePath = joinPath dir ".gitignore"
    exists <- Host.fileExists yamlPath
    if exists && not cfg.force then do
      Console.error
        ("[pypurs] error: " <> yamlPath <> " already exists (pass --force to overwrite)")
      exitFailure
    else do
      mkdirAndWriteIfChanged dir yamlPath (starterSpagoYaml cfg.pkgName)
      mkdirAndWriteIfChanged srcDir pursPath starterMainPurs
      mkdirAndWriteIfChanged srcDir pyPath starterMainPy
      mkdirAndWriteIfChanged dir gitignorePath "output/\n.spago/\n__pycache__/\n.venv/\n"
      Console.log ("Created pypurs starter project in " <> dir)
      Console.log
        ( "Run:\n  cd " <> dir
            <> "\n  pypurs --main Main && python3 output/Main/main.py"
            <> "\n  pypurs --daemon --dev --main Main   (fast inner loop)"
        )

parseInitArgs
  :: Array String -> Either String { dir :: String, pkgName :: String, force :: Boolean }
parseInitArgs args = go 0 Nothing false
  where
  go i mbDir force = case Array.index args i of
    Nothing ->
      let
        dir = case mbDir of
          Just d -> d
          Nothing -> "."
        pkgName = sanitizePkgName dir
      in
        Right { dir, pkgName, force }
    Just "--force" -> go (i + 1) mbDir true
    Just a
      | SCU.take 1 a == "-" -> Left ("Unknown init option: " <> a)
      | Nothing <- mbDir -> go (i + 1) (Just a) force
      | otherwise -> Left ("Unexpected argument: " <> a)

sanitizePkgName :: String -> String
sanitizePkgName dir =
  let
    trimmed = stripTrailingSlashes dir
  in
    if trimmed == "." || trimmed == "" then "pypurs-hello"
    else case Array.last (String.split (String.Pattern "/") trimmed) of
      Just base | base /= "" ->
        let
          normalized = normalizeSpagoName base
        in
          if normalized == "" then "pypurs-hello" else normalized
      _ -> "pypurs-hello"
  where
  stripTrailingSlashes s =
    let
      n = SCU.length s
    in
      if n > 0 && SCU.drop (n - 1) s == "/" then stripTrailingSlashes (SCU.take (n - 1) s)
      else s

  normalizeSpagoName raw =
    let
      chars = SCU.toCharArray (String.toLower raw)
      mapped = map (\c -> if isSpagoIdentChar c then c else '-') chars
      collapsed = collapseDashes mapped
    in
      SCU.fromCharArray (trimDashes collapsed)

  isSpagoIdentChar c =
    (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')

  collapseDashes cs =
    Array.foldl
      ( \acc c ->
          if c == '-' && Array.last acc == Just '-' then acc
          else Array.snoc acc c
      )
      []
      cs

  trimDashes cs =
    let
      noLead = Array.dropWhile (_ == '-') cs
      noTrail = Array.reverse (Array.dropWhile (_ == '-') (Array.reverse noLead))
    in
      noTrail

starterSpagoYaml :: String -> String
starterSpagoYaml pkgName = String.joinWith "\n"
  [ "package:"
  , "  name: " <> pkgName
  , "  dependencies: []"
  , "workspace:"
  , "  packageSet:"
  , "    registry: 77.10.1"
  , ""
  ]

starterMainPurs :: String
starterMainPurs = String.joinWith "\n"
  [ "module Main where"
  , ""
  , "foreign import data Effect :: Type -> Type"
  , "foreign import data Unit :: Type"
  , ""
  , "foreign import greet :: String -> String"
  , "foreign import printLine :: String -> Effect Unit"
  , ""
  , "main :: Effect Unit"
  , "main = printLine (greet \"pypurs\")"
  , ""
  ]

starterMainPy :: String
starterMainPy = String.joinWith "\n"
  [ "def greet(name: str) -> str:"
  , "    return f'Hello from {name}!'"
  , ""
  , ""
  , "def printLine(msg: str) -> None:"
  , "    print(msg)"
  , ""
  ]
