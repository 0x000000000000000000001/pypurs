-- | Conservative Python FFI cross-module reference scanner for `Purlog.Demand`.
-- | Detects mangled `_ps` module tokens (`m_<Mod>`, `f_<Mod>`) and shared
-- | top-level `sys.modules["..."]` provider/consumer registrations.
module Pypurs.Analysis.PurlogDemand.FfiScan
  ( buildMangledModMap
  , collectSysModulesEdges
  , scanMangledTokens
  , scanPyFfiEdges
  , scanPyFfiTargets
  , scanSysModKeys
  ) where

import Prelude

import Data.Array as Array
import Data.Foldable (foldl)
import Data.Map (Map)
import Data.Map as Map
import Data.Maybe (Maybe(..), fromMaybe)
import Data.Set (Set)
import Data.Set as Set
import Data.String as String
import Data.String.CodeUnits as SCU
import Data.String.Pattern (Pattern(..))
import Data.Tuple (Tuple(..))
import Pypurs.PyAst.Names (mangleForeignModuleName, mangleModuleName)
import PureScript.Backend.Optimizer.CoreFn (ModuleName(..))

-- | Map mangled `_ps` module tokens (`m_<Mod>`, `f_<Mod>`) back to PureScript module names.
buildMangledModMap :: Array String -> Map String String
buildMangledModMap = foldl addMangled Map.empty
  where
  addMangled acc name =
    let
      mn = ModuleName name
    in
      Map.insert (mangleModuleName mn) name (Map.insert (mangleForeignModuleName mn) name acc)

-- | Scan all resolved Python FFI sources for cross-module references among known modules.
scanPyFfiEdges
  :: Array String
  -> Map ModuleName String
  -> Array { fromMod :: String, toMod :: String }
scanPyFfiEdges knownMods foreignMap =
  if Map.isEmpty foreignMap then []
  else
    let
      modByMangled = buildMangledModMap knownMods
      entries = Map.toUnfoldable foreignMap :: Array (Tuple ModuleName String)
    in
      scanPyFfiTargets modByMangled entries

-- | Scan Python FFI sources for cross-module references:
-- | 1. Mangled `_ps` module tokens (`m_<Mod>`, `f_<Mod>`), catching `from _ps import ...`,
-- |    `from . import ...`, and direct attribute lookups.
-- | 2. Shared `sys.modules["..."]` keys registered at top level by one FFI file and
-- |    read by another.
scanPyFfiTargets
  :: Map String String
  -> Array (Tuple ModuleName String)
  -> Array { fromMod :: String, toMod :: String }
scanPyFfiTargets modByMangled entries =
  let
    mangledEdges = Array.concatMap
      ( \(Tuple (ModuleName nm) src) ->
          if String.null src then []
          else map (\toMod -> { fromMod: nm, toMod }) (scanMangledTokens modByMangled src)
      )
      entries
    sysModEdges = collectSysModulesEdges entries
  in
    mangledEdges <> sysModEdges

scanMangledTokens :: Map String String -> String -> Array String
scanMangledTokens modByMangled src = Array.fromFoldable (go 0 Set.empty)
  where
  len = SCU.length src
  isIdentChar c =
    (c >= 'A' && c <= 'Z')
      || (c >= 'a' && c <= 'z')
      || (c >= '0' && c <= '9')
      || c == '_'
  scanWord pos = case SCU.charAt pos src of
    Just c | isIdentChar c -> scanWord (pos + 1)
    _ -> pos
  go i acc
    | i >= len = acc
    | otherwise = case SCU.charAt i src of
        Just c | isIdentChar c ->
          let
            end = scanWord i
            acc' =
              if (c == 'm' || c == 'f') && SCU.charAt (i + 1) src == Just '_' then
                case Map.lookup (SCU.slice i end src) modByMangled of
                  Just toMod -> Set.insert toMod acc
                  _ -> acc
              else acc
          in
            go end acc'
        _ -> go (i + 1) acc

collectSysModulesEdges
  :: Array (Tuple ModuleName String) -> Array { fromMod :: String, toMod :: String }
collectSysModulesEdges entries =
  let
    providers = foldl addProviders Map.empty entries
  in
    if Map.isEmpty providers then []
    else Array.concatMap (edgesForConsumer providers) entries
  where
  addProviders acc (Tuple (ModuleName nm) src) =
    if not (String.contains (Pattern "sys.modules[") src) then acc
    else
      foldl
        ( \m line -> case extractTopLevelSysModKey line of
            Just key -> Map.alter (\prev -> Just (Set.insert nm (fromMaybe Set.empty prev))) key m
            Nothing -> m
        )
        acc
        (String.split (Pattern "\n") src)
  edgesForConsumer providers (Tuple (ModuleName nm) src) =
    if not (String.contains (Pattern "sys.modules") src) then []
    else
      let
        keys = Array.fromFoldable (scanSysModKeys src)
      in
        Array.concatMap
          ( \k -> case Map.lookup k providers of
              Nothing -> []
              Just provs -> Array.mapMaybe
                (\p -> if p /= nm then Just { fromMod: nm, toMod: p } else Nothing)
                (Array.fromFoldable provs)
          )
          keys

extractTopLevelSysModKey :: String -> Maybe String
extractTopLevelSysModKey line =
  case String.stripPrefix (Pattern "sys.modules[") line of
    Nothing -> Nothing
    Just rest -> do
      Tuple key afterQuote <- extractQuotedPrefix rest
      let afterBracket = String.trim (fromMaybe "" (String.stripPrefix (Pattern "]") afterQuote))
      if SCU.take 1 afterBracket == "=" && SCU.take 2 afterBracket /= "==" then Just key
      else Nothing

scanSysModKeys :: String -> Set String
scanSysModKeys src = go 0 Set.empty
  where
  len = SCU.length src
  go i acc
    | i >= len = acc
    | otherwise = case SCU.indexOf' (Pattern "sys.modules") i src of
        Nothing -> acc
        Just idx ->
          let
            after = SCU.drop (idx + 11) src
            mbKey = case SCU.charAt 0 after of
              Just '[' -> map (\(Tuple k _) -> k) (extractQuotedPrefix (SCU.drop 1 after))
              Just '.' -> case String.stripPrefix (Pattern ".get(") after of
                Just r -> map (\(Tuple k _) -> k) (extractQuotedPrefix (String.trim r))
                Nothing -> Nothing
              _ -> Nothing
            acc' = case mbKey of
              Just k | k /= "" -> Set.insert k acc
              _ -> acc
          in
            go (idx + 11) acc'

extractQuotedPrefix :: String -> Maybe (Tuple String String)
extractQuotedPrefix s =
  let
    q = SCU.take 1 s
  in
    if q /= "\"" && q /= "'" then Nothing
    else
      let
        body = SCU.drop 1 s
      in
        case String.indexOf (Pattern q) body of
          Nothing -> Nothing
          Just endIdx -> Just (Tuple (SCU.take endIdx body) (SCU.drop (endIdx + 1) body))
