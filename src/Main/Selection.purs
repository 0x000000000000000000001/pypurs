-- | Select target main modules and prune CoreFn modules to their reachable import closure.
module Main.Selection
  ( selectTargetMains
  , selectModules
  ) where

import Prelude

import Data.Array as Array
import Data.Either (Either(..))
import Data.Foldable (foldl)
import Data.List (List(..))
import Data.List as List
import Data.Map as Map
import Data.Maybe (Maybe(..), fromMaybe)
import Data.Newtype (unwrap)
import Data.Set (Set)
import Data.Set as Set
import PureScript.Backend.Optimizer.CoreFn (Ann, Ident(..), Module(..), importName)

selectTargetMains :: Maybe String -> Array (Module Ann) -> Either String (Array String)
selectTargetMains mbMain modules = case mbMain of
  Just mainMod ->
    case Array.find (\(Module m) -> unwrap m.name == mainMod) modules of
      Nothing -> Left ("Entry module not found: " <> mainMod)
      Just (Module m) ->
        if Array.elem (Ident "main") m.exports then Right [ mainMod ]
        else Left ("Entry module " <> mainMod <> " does not export `main`")
  Nothing ->
    Right $ Array.mapMaybe
      (\(Module m) -> if Array.elem (Ident "main") m.exports then Just (unwrap m.name) else Nothing)
      modules

selectModules :: Array String -> List (Module Ann) -> List (Module Ann)
selectModules targetMains modules
  | Array.null targetMains = modules
  | otherwise =
      let
        depMap = foldl
          ( \acc (Module m) -> Map.insert (unwrap m.name) (map (unwrap <<< importName) m.imports)
              acc
          )
          Map.empty
          modules
        keep = reachable depMap targetMains
      in
        List.filter (\(Module m) -> Set.member (unwrap m.name) keep) modules

reachable :: Map.Map String (Array String) -> Array String -> Set String
reachable depMap roots = go Set.empty (List.fromFoldable roots)
  where
  go visited = case _ of
    Nil -> visited
    Cons cur rest ->
      if Set.member cur visited then go visited rest
      else
        let
          visited' = Set.insert cur visited
          deps = fromMaybe [] (Map.lookup cur depMap)
          next = foldl (\q d -> if Set.member d visited' then q else Cons d q) rest deps
        in
          go visited' next
