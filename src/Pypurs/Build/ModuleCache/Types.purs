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
  , planSelfKeys
  ) where

import Prelude

import Data.Array as Array
import Data.Either (Either(..))
import Data.Foldable (foldl)
import Data.Map (Map)
import Data.Map as Map
import Data.Maybe (Maybe(..))
import Data.Set (Set)
import Data.String as String
import Data.Tuple (Tuple(..))
import Effect (Effect)
import Pypurs.Build.CacheBin as Bin
import Pypurs.Build.CacheWire
  ( CachedMeta
  , EncodedImplSection
  , ReadArity
  , ReadImpl
  , ReadOwnerHash
  , decodeFnConv
  , encodeFnConv
  )
import Pypurs.CodeGen.Convert.Env (CtorMetaMap, FnArityMap)
import Pypurs.TastPass.StaticSpec.Support (StaticDicts)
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
  , pureFfiHash :: String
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
  , hasDicts :: Boolean
  , loadDicts :: Effect StaticDicts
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
  , exportedDicts :: StaticDicts
  , runtimeHelpers :: Array String
  , hasForeign :: Boolean
  , foreignSha :: String
  , modularPy :: Maybe String
  , modularSha :: String
  , bundleBlock :: Maybe String
  , encodedImpl :: Maybe EncodedImplSection
  , reads :: Maybe Observation.Reads
  , readDicts :: Array ReadImpl
  , readArities :: Array ReadArity
  , readCtors :: Array ReadOwnerHash
  }

collectMetaOwners :: CachedMeta -> Array String
collectMetaOwners m = Array.nub $
  map _.owner m.readImpls
    <> map _.owner m.readDicts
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

planSelfKeys
  :: CacheContext
  -> Array ModuleInput
  -> Either String
       { orderedNames :: Array String
       , indexByName :: Map String Int
       , selfKeys :: Map String String
       }
planSelfKeys ctx modules = do
  names <- foldl addUnique (Right Map.empty) (Array.mapWithIndex Tuple modules)
  let contextKey = hashContext ctx
  selfKeys <- foldl (addKey contextKey) (Right Map.empty) modules
  pure { orderedNames: map _.name modules, indexByName: names, selfKeys }
  where
  addUnique acc (Tuple i m) = do
    seen <- acc
    if m.name == "" || Map.member m.name seen then Left ("Duplicate module: " <> m.name)
    else Right (Map.insert m.name i seen)
  addKey contextKey acc m = do
    ks <- acc
    if m.coreFnDigest == "" then Left ("Missing digest for " <> m.name)
    else
      let
        key = Bin.sha256Utf8 $ String.joinWith "\n"
          [ contextKey
          , m.name
          , m.coreFnDigest
          , if m.hasForeign then "1:" <> m.foreignSha else "0:"
          ]
      in
        Right (Map.insert m.name key ks)

hashContext :: CacheContext -> String
hashContext ctx = Bin.sha256Utf8 $ String.joinWith "\n"
  [ "pypurs-cache-v4"
  , ctx.pypursVersion
  , if ctx.devMode then "dev" else "release"
  , ctx.directivesHash
  , ctx.pureFfiHash
  ]
