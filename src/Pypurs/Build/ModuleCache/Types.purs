-- | Shared types and helpers for the observation-driven modular cache v2.
module Pypurs.Build.ModuleCache.Types
  ( CacheContext
  , ModuleInput
  , CacheSession
  , LoadedEntry
  , OwnerExports
  , PreloadedBuild
  , FreshSaveInput
  , cacheCorruptMarker
  , collectMetaOwners
  , encodeArityMap
  , decodeArityMap
  ) where

import Prelude

import Data.Array as Array
import Data.Map (Map)
import Data.Map as Map
import Data.Maybe (Maybe(..))
import Data.Set (Set)
import Data.Tuple (Tuple(..))
import Effect (Effect)
import Pypurs.Build.CacheBin as Bin
import Pypurs.Build.CacheWire
  ( CachedMeta
  , EncodedImplSection
  , ReadArity
  , ReadOwnerHash
  , decodeFnConv
  , encodeFnConv
  )
import Pypurs.CodeGen.Convert.Env (CtorMetaMap, FnArityMap)
import PureScript.Backend.Optimizer.Convert (BackendModule)
import PureScript.Backend.Optimizer.CoreFn (Ident(..), ModuleName, Qualified(..))
import PureScript.Backend.Optimizer.Observation as Observation
import PureScript.Backend.Optimizer.Semantics (InlineDirectiveMap)

cacheCorruptMarker :: String
cacheCorruptMarker = "__PYPURS_MODULE_CACHE_CORRUPT__"

type CacheContext =
  { pypursVersion :: String
  , outputDir :: String
  , emitModular :: Boolean
  , emitBundle :: Boolean
  , devMode :: Boolean
  , directivesHash :: String
  , baseDirectives :: InlineDirectiveMap
  }

type ModuleInput =
  { name :: String
  , coreFnDigest :: String
  , foreignSha :: String
  , hasForeign :: Boolean
  , dependencies :: Array String
  }

type CacheSession =
  { directory :: String
  , outputDir :: String
  , emitModular :: Boolean
  , emitBundle :: Boolean
  , devMode :: Boolean
  , baseDirectives :: InlineDirectiveMap
  , selfKeys :: Map String String
  , orderedNames :: Array String
  , indexByName :: Map String Int
  , recordSummary :: { hits :: Int, misses :: Int, stores :: Int } -> Effect Unit
  , report :: Effect Unit
  }

type LoadedEntry =
  { name :: String
  , selfKey :: String
  , meta :: CachedMeta
  , diskOk :: Boolean
  }

type OwnerExports =
  { ctors :: CtorMetaMap
  , ctorsHash :: String
  , arities :: FnArityMap
  }

type PreloadedBuild =
  { index :: Bin.CacheIndex
  , live :: Bin.LiveState
  , implMemo :: Bin.ImplMemo
  , ownerExports :: Bin.OwnerStore OwnerExports
  , loaded :: Map String LoadedEntry
  , restoredHeaders :: Map String BackendModule
  , candidates :: Map String LoadedEntry
  , schedulingHints :: Map String (Array String)
  , provenHits :: Set String
  }

type FreshSaveInput =
  { name :: String
  , backend :: BackendModule
  , ctors :: CtorMetaMap
  , arities :: FnArityMap
  , runtimeHelpers :: Array String
  , hasForeign :: Boolean
  , foreignSha :: String
  , modularPy :: Maybe String
  , modularSha :: String
  , bundleBlock :: Maybe String
  , encodedImpl :: Maybe EncodedImplSection
  , reads :: Maybe Observation.Reads
  , readArities :: Array ReadArity
  , readCtors :: Array ReadOwnerHash
  }

collectMetaOwners :: CachedMeta -> Array String
collectMetaOwners m = Array.nub $
  map _.owner m.readImpls
    <> map _.owner m.readDirectives
    <> map _.owner m.readArities
    <> map _.owner m.readCtors

encodeArityMap :: FnArityMap -> Map String Int
encodeArityMap m =
  Map.fromFoldable $
    map (\(Tuple (Qualified _ (Ident id_)) conv) -> Tuple id_ (encodeFnConv conv))
      (Map.toUnfoldable m :: Array _)

decodeArityMap :: ModuleName -> Map String Int -> FnArityMap
decodeArityMap mn m =
  Map.fromFoldable $
    map (\(Tuple id_ n) -> Tuple (Qualified (Just mn) (Ident id_)) (decodeFnConv n))
      (Map.toUnfoldable m :: Array _)
