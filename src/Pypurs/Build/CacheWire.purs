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
  , BinWriter
  , beginBindingHash
  , endBindingHash
  , failReader
  , finishWriter
  , newDualWriter
  , newWriter
  , readStr
  , readU8
  , readVarInt
  , sha256Utf8
  , writeStr
  , writeU8
  , writeVarInt
  )
import Pypurs.Build.CacheWire.Analysis
  ( readAnalysis
  , readExternImpl
  , writeAnalysis
  , writeExternImpl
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
import PureScript.Backend.Optimizer.Convert (BackendImplementations, BackendModule)
import PureScript.Backend.Optimizer.CoreFn (Ident(..), ModuleName, Qualified(..))
import PureScript.Backend.Optimizer.Semantics
  ( EvalRef(..)
  , InlineAccessor(..)
  , InlineDirective(..)
  , InlineDirectiveMap
  )
import PureScript.Backend.Optimizer.Syntax (Level(..))

type ImplHash = { ident :: String, hash :: String }
type CtorRecord = { ident :: String, size :: Int, tag :: Int, arity :: Int }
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
  , readImpls :: Array ReadImpl
  , readDirectives :: Array ReadDirective
  , readArities :: Array ReadArity
  , readCtors :: Array ReadOwnerHash
  }

type CachedPy =
  { modularPy :: Maybe String
  , bundleBlock :: Maybe String
  }

type EncodedImplSection =
  { bytes :: BinBytes
  , implHashes :: Array ImplHash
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
        { ident, size: info.size, tag: info.tag, arity: info.arity }
    )
    (Map.toUnfoldable ctors :: Array _)

recordsToCtors :: ModuleName -> Array CtorRecord -> CtorMetaMap
recordsToCtors mn recs =
  Map.fromFoldable $ map
    (\r -> Tuple (Qualified (Just mn) (Ident r.ident)) { size: r.size, tag: r.tag, arity: r.arity })
    recs

hashCtorRecords :: Array CtorRecord -> String
hashCtorRecords recs =
  sha256Utf8 $ String.joinWith "\n" $
    map (\r -> r.ident <> ":" <> show r.size <> ":" <> show r.tag <> ":" <> show r.arity) recs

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

writeInlineAccessor :: BinWriter -> InlineAccessor -> Effect Unit
writeInlineAccessor w = case _ of
  InlineProp s -> writeU8 w 0 *> writeStr w s
  InlineSpineProp s -> writeU8 w 1 *> writeStr w s
  InlineRef -> writeU8 w 2

readInlineAccessor :: BinReader -> Effect InlineAccessor
readInlineAccessor r = readU8 r >>= case _ of
  0 -> InlineProp <$> readStr r
  1 -> InlineSpineProp <$> readStr r
  2 -> pure InlineRef
  _ -> failReader r *> pure InlineRef

writeInlineDirective :: BinWriter -> InlineDirective -> Effect Unit
writeInlineDirective w = case _ of
  InlineDefault -> writeU8 w 0
  InlineNever -> writeU8 w 1
  InlineAlways -> writeU8 w 2
  InlineArity n -> writeU8 w 3 *> writeVarInt w n

readInlineDirective :: BinReader -> Effect InlineDirective
readInlineDirective r = readU8 r >>= case _ of
  0 -> pure InlineDefault
  1 -> pure InlineNever
  2 -> pure InlineAlways
  3 -> InlineArity <$> readVarInt r
  _ -> failReader r *> pure InlineDefault

writeEvalRef :: BinWriter -> EvalRef -> Effect Unit
writeEvalRef w = case _ of
  EvalExtern qi -> writeU8 w 0 *> writeQualIdent w qi
  EvalLocal mbId (Level lvl) ->
    writeU8 w 1 *> writeMaybe w (\w' (Ident s) -> writeStr w' s) mbId *> writeVarInt w lvl

readEvalRef :: BinReader -> Effect EvalRef
readEvalRef r = readU8 r >>= case _ of
  0 -> EvalExtern <$> readQualIdent r
  1 -> do
    mbId <- readMaybe r (\r' -> Ident <$> readStr r')
    lvl <- readVarInt r
    pure (EvalLocal mbId (Level lvl))
  _ -> failReader r *> pure (EvalLocal Nothing (Level 0))

writeDirectiveMap :: BinWriter -> InlineDirectiveMap -> Effect Unit
writeDirectiveMap w =
  writeMap w writeEvalRef (\w' -> writeMap w' writeInlineAccessor writeInlineDirective)

readDirectiveMap :: BinReader -> Effect InlineDirectiveMap
readDirectiveMap r = readMap r readEvalRef
  (\r' -> readMap r' readInlineAccessor readInlineDirective)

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
  writeArray w writeReadImpl m.readImpls
  writeArray w writeReadDir m.readDirectives
  writeArray w writeReadArity m.readArities
  writeArray w (\w' r -> writeStr w' r.owner *> writeStr w' r.expectedHash) m.readCtors
  finishWriter w
  where
  writeCtorRec w' c =
    writeStr w' c.ident *> writeVarInt w' c.size *> writeVarInt w' c.tag *> writeVarInt w' c.arity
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
    readImpls <- readArray wr.r readReadImpl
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
        , readImpls
        , readDirectives
        , readArities
        , readCtors
        }
      else Nothing
  where
  readCtorRec r' =
    { ident: _, size: _, tag: _, arity: _ } <$> readStr r' <*> readVarInt r' <*> readVarInt r'
      <*> readVarInt r'
  readReadImpl r' =
    { owner: _, ident: _, expectedHash: _ } <$> readStr r' <*> readStr r' <*> readStr r'
  readReadDir r' = do
    owner <- readStr r'
    ident <- readStr r'
    expected <- readMaybe r' (\r2 -> readMap r2 readInlineAccessor readInlineDirective)
    pure { owner, ident, expected }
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

encodeAndHashImplSection :: BackendImplementations -> Effect EncodedImplSection
encodeAndHashImplSection impls = do
  w <- newDualWriter
  let entries = Map.toUnfoldable impls :: Array _
  writeVarInt w (Array.length entries)
  implHashes <- goEntries w entries []
  bytes <- finishWriter w
  pure { bytes, implHashes }
  where
  goEntries w remaining acc = case Array.uncons remaining of
    Nothing -> pure acc
    Just { head: Tuple qi (Tuple an impl), tail } -> do
      beginBindingHash w
      writeQualIdent w qi
      writeAnalysis w an
      writeExternImpl w impl
      hash <- endBindingHash w
      let Ident ident = case qi of Qualified _ id_ -> id_
      goEntries w tail (Array.snoc acc { ident, hash })

decodeImplSection :: BinBytes -> Effect (Maybe BackendImplementations)
decodeImplSection bytes = openWireReader bytes >>= case _ of
  Nothing -> pure Nothing
  Just wr -> do
    count <- readVarInt wr.r
    entries <- readN wr count []
    ok <- wireReaderAtEnd wr
    pure $ if ok then Just (Map.fromFoldable entries) else Nothing
  where
  readN wr remaining acc
    | remaining <= 0 = pure acc
    | otherwise = do
        qi <- readQualIdent wr.r
        an <- readAnalysis wr.r
        impl <- readExternImpl wr
        readN wr (remaining - 1) (Array.snoc acc (Tuple qi (Tuple an impl)))
