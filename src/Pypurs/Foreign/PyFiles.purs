-- | Discover and read sibling Python FFI `.py` files alongside `.purs` modules.
module Pypurs.Foreign.PyFiles
  ( resolveForeignPy
  , resolveForeignPyPaths
  ) where

import Prelude

import Data.Array as Array
import Data.Either (Either(..))
import Data.Foldable (foldl)
import Data.Map (Map)
import Data.Map as Map
import Data.Maybe (Maybe(..))
import Data.Newtype (unwrap)
import Data.String as String
import Data.String.CodeUnits as SCU
import Data.String.Pattern (Pattern(..), Replacement(..))
import Effect (Effect)
import PureScript.Backend.Optimizer.CoreFn (Ann, Module(..), ModuleName(..))

type FfiReadResult =
  { found :: Boolean
  , source :: String
  , error :: String
  }

foreign import readFirstExistingPyImpl :: Array String -> Effect FfiReadResult

-- | Resolve sibling `.py` FFI files for every module that declares `foreign import`s.
resolveForeignPy
  :: Array String
  -> Array (Module Ann)
  -> Effect (Either (Array String) (Map ModuleName String))
resolveForeignPy ffiDirs modules = go 0 [] Map.empty
  where
  len = Array.length modules

  go idx errs acc
    | idx >= len =
        pure if Array.null errs then Right acc else Left errs
    | otherwise = case Array.index modules idx of
        Nothing -> go (idx + 1) errs acc
        Just (Module m) ->
          if Map.isEmpty m.foreign then
            go (idx + 1) errs acc
          else do
            let candidates = candidatePaths ffiDirs m.path m.name
            res <- readFirstExistingPyImpl candidates
            if res.error /= "" then
              go (idx + 1)
                ( Array.snoc errs
                    ("Failed to read Python FFI for " <> unwrap m.name <> ": " <> res.error)
                )
                acc
            else if res.found then
              go (idx + 1) errs (Map.insert m.name res.source acc)
            else
              go (idx + 1) errs acc

-- | Best-effort read of sibling or `--ffi-dir` Python FFI files for a list of module paths.
resolveForeignPyPaths
  :: forall r
   . Array String
  -> Array { name :: String, path :: String | r }
  -> Effect (Map ModuleName String)
resolveForeignPyPaths ffiDirs nodes = go 0 Map.empty
  where
  len = Array.length nodes

  go idx acc
    | idx >= len = pure acc
    | otherwise = case Array.index nodes idx of
        Nothing -> go (idx + 1) acc
        Just n -> do
          let mn = ModuleName n.name
          let candidates = candidatePaths ffiDirs n.path mn
          res <- readFirstExistingPyImpl candidates
          if res.found && res.error == "" then
            go (idx + 1) (Map.insert mn res.source acc)
          else
            go (idx + 1) acc

candidatePaths :: Array String -> String -> ModuleName -> Array String
candidatePaths ffiDirs pursPath (ModuleName modName) =
  let
    sibling = replacePursExt pursPath
    slashRel = String.replaceAll (Pattern ".") (Replacement "/") modName <> ".py"
    dotRel = modName <> ".py"
    fromDirs = foldl
      (\acc dir -> acc <> [ dir <> "/" <> slashRel, dir <> "/" <> dotRel ])
      []
      ffiDirs
  in
    (if sibling == "" then [] else [ sibling ]) <> fromDirs

replacePursExt :: String -> String
replacePursExt p =
  let
    n = SCU.length p
  in
    if n > 5 && SCU.drop (n - 5) p == ".purs" then SCU.take (n - 5) p <> ".py"
    else ""
