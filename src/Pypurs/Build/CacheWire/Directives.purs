-- | Binary wire codecs for PBO inline directives and `StaticDict` entries.
module Pypurs.Build.CacheWire.Directives
  ( writeInlineAccessor
  , readInlineAccessor
  , writeInlineDirective
  , readInlineDirective
  , writeDirectiveMap
  , readDirectiveMap
  , writeStaticDict
  , readStaticDict
  ) where

import Prelude

import Data.Maybe (Maybe(..))
import Data.Tuple (Tuple(..))
import Effect (Effect)
import Pypurs.Build.CacheBin
  ( BinReader
  , BinWriter
  , failReader
  , readStr
  , readU8
  , readVarInt
  , writeStr
  , writeU8
  , writeVarInt
  )
import Pypurs.Build.CacheWire.ExprType (WireReader)
import Pypurs.Build.CacheWire.Primitives
  ( readArray
  , readMap
  , readMaybe
  , readQualIdent
  , writeArray
  , writeMap
  , writeMaybe
  , writeQualIdent
  )
import Pypurs.Build.CacheWire.Syntax (readNeutralExpr, writeNeutralExpr)
import Pypurs.Build.CacheWire.SyntaxOps (readBinder, readPropExpr, writeBinder, writePropExpr)
import Pypurs.TastPass.StaticSpec.Support (StaticDict)
import PureScript.Backend.Optimizer.CoreFn (Ident(..))
import PureScript.Backend.Optimizer.Semantics
  ( EvalRef(..)
  , InlineAccessor(..)
  , InlineDirective(..)
  , InlineDirectiveMap
  )
import PureScript.Backend.Optimizer.Syntax (Level(..))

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

writeStaticDict :: BinWriter -> StaticDict -> Effect Unit
writeStaticDict w dict = do
  writeArray w (\w' f -> writeBinder w' (Tuple f.ident f.level) *> writeNeutralExpr w' f.value)
    dict.frames
  writeArray w (writePropExpr writeNeutralExpr) dict.props

readStaticDict :: WireReader -> Effect StaticDict
readStaticDict wr = do
  frames <- readArray wr.r \r' -> do
    Tuple ident level <- readBinder r'
    value <- readNeutralExpr wr
    pure { ident, level, value }
  props <- readArray wr.r (\_ -> readPropExpr readNeutralExpr wr)
  pure { frames, props }
