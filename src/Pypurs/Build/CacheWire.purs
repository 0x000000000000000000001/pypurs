-- | Sectioned binary wire codecs for pypurs modular cache v2 metadata,
-- | emitted Python payloads (modular + bundle block), and PBO implementations
-- | with per-binding SHA-256 hashes for early cutoff.
module Pypurs.Build.CacheWire
  ( ImplHash
  , CtorRecord
  , ReadImpl
  , ReadDirective
  , ReadArity
  , ReadOwnerHash
  , CachedMeta
  , CachedPy
  , CachedImplSection
  , EncodedImplSection
  , encodeFnConv
  , decodeFnConv
  , ctorsToRecords
  , recordsToCtors
  , hashCtorRecords
  , encodeMeta
  , decodeMeta
  , encodePy
  , decodePy
  , encodeAndHashImplSection
  , decodeImplSection
  , emptyHeaderModule
  ) where

import Prelude

import Data.Array as Array
import Data.Map (Map)
import Data.Map as Map
import Data.Maybe (Maybe(..))
import Data.Set as Set
import Data.String as String
import Data.Tuple (Tuple(..))
import Effect (Effect)
import Pypurs.Build.CacheBin
  ( BinBytes
  , BinReader
  , beginBindingHash
  , endBindingHash
  , finishWriter
  , newDualWriter
  , newWriter
  , readStr
  , readVarInt
  , sha256Utf8
  , writeStr
  , writeVarInt
  )
import Pypurs.Build.CacheWire.Analysis
  ( readAnalysis
  , readExternImpl
  , writeAnalysis
  , writeExternImpl
  )
import Pypurs.Build.CacheWire.Directives
  ( readDirectiveMap
  , readInlineAccessor
  , readInlineDirective
  , readStaticDict
  , writeDirectiveMap
  , writeInlineAccessor
  , writeInlineDirective
  , writeStaticDict
  )
import Pypurs.Build.CacheWire.ExprType (openWireReader, wireReaderAtEnd)
import Pypurs.Build.CacheWire.Primitives
  ( readArray
  , readBool
  , readMap
  , readMaybe
  , readQualIdent
  , writeArray
  , writeBool
  , writeMap
  , writeMaybe
  , writeQualIdent
  )
import Pypurs.CodeGen.Convert.Env (CtorMetaMap, FnConv(..))
import Pypurs.TastPass.StaticSpec.Support (StaticDicts)
import PureScript.Backend.Optimizer.Convert (BackendImplementations, BackendModule)
import PureScript.Backend.Optimizer.CoreFn (Ident(..), ModuleName, Qualified(..))
import PureScript.Backend.Optimizer.Semantics
  ( InlineAccessor
  , InlineDirective
  , InlineDirectiveMap
  )

type ImplHash = { ident :: String, hash :: String }
type CtorRecord = { ident :: String, size :: Int, tag :: Int, arity :: Int, isEnum :: Boolean }
type ReadImpl = { owner :: String, ident :: String, expectedHash :: String }

type ReadDirective =
  { owner :: String
  , ident :: String
  , expected :: Maybe (Map InlineAccessor InlineDirective)
  }

type ReadArity = { owner :: String, key :: String, expected :: Maybe Int }
type ReadOwnerHash = { owner :: String, expectedHash :: String }

type CachedMeta =
  { moduleName :: String
  , hasModular :: Boolean
  , modularSha :: String
  , hasBundle :: Boolean
  , hasForeign :: Boolean
  , foreignSha :: String
  , runtimeHelpers :: Array String
  , directives :: InlineDirectiveMap
  , ctors :: Array CtorRecord
  , ctorsHash :: String
  , arities :: Map String Int
  , implHashes :: Array ImplHash
  , dictHashes :: Array ImplHash
  , readImpls :: Array ReadImpl
  , readDicts :: Array ReadImpl
  , readDirectives :: Array ReadDirective
  , readArities :: Array ReadArity
  , readCtors :: Array ReadOwnerHash
  }

type CachedPy =
  { modularPy :: Maybe String
  , bundleBlock :: Maybe String
  }

type CachedImplSection =
  { implementations :: BackendImplementations
  , exportedDicts :: StaticDicts
  }

type EncodedImplSection =
  { bytes :: BinBytes
  , implHashes :: Array ImplHash
  , dictHashes :: Array ImplHash
  }

encodeFnConv :: FnConv -> Int
encodeFnConv = case _ of
  FnPureUncurried n -> n
  FnEffectDirect n -> negate (n + 1)

decodeFnConv :: Int -> FnConv
decodeFnConv n
  | n < 0 = FnEffectDirect (negate n - 1)
  | otherwise = FnPureUncurried n

ctorsToRecords :: CtorMetaMap -> Array CtorRecord
ctorsToRecords ctors =
  map
    ( \(Tuple (Qualified _ (Ident ident)) info) ->
        { ident, size: info.size, tag: info.tag, arity: info.arity, isEnum: info.isEnum }
    )
    (Map.toUnfoldable ctors :: Array _)

recordsToCtors :: ModuleName -> Array CtorRecord -> CtorMetaMap
recordsToCtors mn recs =
  Map.fromFoldable $ map
    ( \r -> Tuple (Qualified (Just mn) (Ident r.ident))
        { size: r.size, tag: r.tag, arity: r.arity, isEnum: r.isEnum }
    )
    recs

hashCtorRecords :: Array CtorRecord -> String
hashCtorRecords recs =
  sha256Utf8 $ String.joinWith "\n" $
    map
      ( \r -> r.ident <> ":" <> show r.size <> ":" <> show r.tag <> ":" <> show r.arity <> ":"
          <> if r.isEnum then "1" else "0"
      )
      recs

emptyHeaderModule :: ModuleName -> InlineDirectiveMap -> BackendModule
emptyHeaderModule name directives =
  { name
  , comments: []
  , imports: Set.empty
  , dataTypes: Map.empty
  , bindings: []
  , exports: Set.empty
  , reExports: Set.empty
  , dataDecls: []
  , classDecls: []
  , foreign: Map.empty
  , implementations: Map.empty
  , directives
  }

encodeMeta :: CachedMeta -> Effect BinBytes
encodeMeta m = do
  w <- newWriter
  writeStr w m.moduleName
  writeBool w m.hasModular
  writeStr w m.modularSha
  writeBool w m.hasBundle
  writeBool w m.hasForeign
  writeStr w m.foreignSha
  writeArray w writeStr m.runtimeHelpers
  writeDirectiveMap w m.directives
  writeArray w writeCtorRec m.ctors
  writeStr w m.ctorsHash
  writeMap w writeStr writeVarInt m.arities
  writeArray w (\w' h -> writeStr w' h.ident *> writeStr w' h.hash) m.implHashes
  writeArray w (\w' h -> writeStr w' h.ident *> writeStr w' h.hash) m.dictHashes
  writeArray w writeReadImpl m.readImpls
  writeArray w writeReadImpl m.readDicts
  writeArray w writeReadDir m.readDirectives
  writeArray w writeReadArity m.readArities
  writeArray w (\w' r -> writeStr w' r.owner *> writeStr w' r.expectedHash) m.readCtors
  finishWriter w
  where
  writeCtorRec w' c =
    writeStr w' c.ident *> writeVarInt w' c.size *> writeVarInt w' c.tag *> writeVarInt w' c.arity
      *> writeBool w' c.isEnum
  writeReadImpl w' r = writeStr w' r.owner *> writeStr w' r.ident *> writeStr w' r.expectedHash
  writeReadDir w' r = do
    writeStr w' r.owner
    writeStr w' r.ident
    writeMaybe w' (\w2 -> writeMap w2 writeInlineAccessor writeInlineDirective) r.expected
  writeReadArity w' r =
    writeStr w' r.owner *> writeStr w' r.key *> writeMaybe w' writeVarInt r.expected

decodeMeta :: BinBytes -> Effect (Maybe CachedMeta)
decodeMeta bytes = openWireReader bytes >>= case _ of
  Nothing -> pure Nothing
  Just wr -> do
    moduleName <- readStr wr.r
    hasModular <- readBool wr.r
    modularSha <- readStr wr.r
    hasBundle <- readBool wr.r
    hasForeign <- readBool wr.r
    foreignSha <- readStr wr.r
    runtimeHelpers <- readArray wr.r readStr
    directives <- readDirectiveMap wr.r
    ctors <- readArray wr.r readCtorRec
    ctorsHash <- readStr wr.r
    arities <- readMap wr.r readStr readVarInt
    implHashes <- readArray wr.r (\r' -> { ident: _, hash: _ } <$> readStr r' <*> readStr r')
    dictHashes <- readArray wr.r (\r' -> { ident: _, hash: _ } <$> readStr r' <*> readStr r')
    readImpls <- readArray wr.r readReadImpl
    readDicts <- readArray wr.r readReadImpl
    readDirectives <- readArray wr.r readReadDir
    readArities <- readArray wr.r readReadArity
    readCtors <- readArray wr.r (\r' -> { owner: _, expectedHash: _ } <$> readStr r' <*> readStr r')
    ok <- wireReaderAtEnd wr
    pure $
      if ok then Just
        { moduleName
        , hasModular
        , modularSha
        , hasBundle
        , hasForeign
        , foreignSha
        , runtimeHelpers
        , directives
        , ctors
        , ctorsHash
        , arities
        , implHashes
        , dictHashes
        , readImpls
        , readDicts
        , readDirectives
        , readArities
        , readCtors
        }
      else Nothing

readCtorRec :: BinReader -> Effect CtorRecord
readCtorRec r' =
  { ident: _, size: _, tag: _, arity: _, isEnum: _ } <$> readStr r' <*> readVarInt r'
    <*> readVarInt r'
    <*> readVarInt r'
    <*> readBool r'

readReadImpl :: BinReader -> Effect ReadImpl
readReadImpl r' =
  { owner: _, ident: _, expectedHash: _ } <$> readStr r' <*> readStr r' <*> readStr r'

readReadDir :: BinReader -> Effect ReadDirective
readReadDir r' = do
  owner <- readStr r'
  ident <- readStr r'
  expected <- readMaybe r' (\r2 -> readMap r2 readInlineAccessor readInlineDirective)
  pure { owner, ident, expected }

readReadArity :: BinReader -> Effect ReadArity
readReadArity r' = do
  owner <- readStr r'
  key <- readStr r'
  expected <- readMaybe r' readVarInt
  pure { owner, key, expected }

encodePy :: CachedPy -> Effect BinBytes
encodePy py = do
  w <- newWriter
  writeMaybe w writeStr py.modularPy
  writeMaybe w writeStr py.bundleBlock
  finishWriter w

decodePy :: BinBytes -> Effect (Maybe CachedPy)
decodePy bytes = openWireReader bytes >>= case _ of
  Nothing -> pure Nothing
  Just wr -> do
    modularPy <- readMaybe wr.r readStr
    bundleBlock <- readMaybe wr.r readStr
    ok <- wireReaderAtEnd wr
    pure $ if ok then Just { modularPy, bundleBlock } else Nothing

encodeAndHashImplSection :: BackendImplementations -> StaticDicts -> Effect EncodedImplSection
encodeAndHashImplSection impls dicts = do
  w <- newDualWriter
  let implEntries = Map.toUnfoldable impls :: Array _
  writeVarInt w (Array.length implEntries)
  implHashes <- goImpls w implEntries []
  let dictEntries = Map.toUnfoldable dicts :: Array _
  writeVarInt w (Array.length dictEntries)
  dictHashes <- goDicts w dictEntries []
  bytes <- finishWriter w
  pure { bytes, implHashes, dictHashes }
  where
  goImpls w remaining acc = case Array.uncons remaining of
    Nothing -> pure acc
    Just { head: Tuple qi (Tuple an impl), tail } -> do
      beginBindingHash w
      writeQualIdent w qi
      writeAnalysis w an
      writeExternImpl w impl
      hash <- endBindingHash w
      let Ident ident = case qi of Qualified _ id_ -> id_
      goImpls w tail (Array.snoc acc { ident, hash })

  goDicts w remaining acc = case Array.uncons remaining of
    Nothing -> pure acc
    Just { head: Tuple qi dict, tail } -> do
      beginBindingHash w
      writeQualIdent w qi
      writeStaticDict w dict
      hash <- endBindingHash w
      let Ident ident = case qi of Qualified _ id_ -> id_
      goDicts w tail (Array.snoc acc { ident, hash })

decodeImplSection :: BinBytes -> Effect (Maybe CachedImplSection)
decodeImplSection bytes = openWireReader bytes >>= case _ of
  Nothing -> pure Nothing
  Just wr -> do
    implCount <- readVarInt wr.r
    impls <- readImpls wr implCount []
    dictCount <- readVarInt wr.r
    dicts <- readDicts wr dictCount []
    ok <- wireReaderAtEnd wr
    pure $
      if ok then Just
        { implementations: Map.fromFoldable impls, exportedDicts: Map.fromFoldable dicts }
      else Nothing
  where
  readImpls wr remaining acc
    | remaining <= 0 = pure acc
    | otherwise = do
        qi <- readQualIdent wr.r
        an <- readAnalysis wr.r
        impl <- readExternImpl wr
        readImpls wr (remaining - 1) (Array.snoc acc (Tuple qi (Tuple an impl)))
  readDicts wr remaining acc
    | remaining <= 0 = pure acc
    | otherwise = do
        qi <- readQualIdent wr.r
        dict <- readStaticDict wr
        readDicts wr (remaining - 1) (Array.snoc acc (Tuple qi dict))
