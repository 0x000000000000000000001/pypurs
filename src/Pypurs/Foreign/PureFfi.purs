-- | Conservative syntactic analyzer for pure curried `# pypurs: raw` Python FFI
-- | wrappers (projections `def f(x): return x`, forwarding applications, and
-- | unit/empty-object shims such as `Unsafe.Coerce.unsafeCoerce` and
-- | `Partial.Unsafe._unsafePartial`), enabling `Pypurs.TastPass.Simplify` to
-- | eliminate zero-cost FFI wrappers generically without hardcoded module names.
module Pypurs.Foreign.PureFfi
  ( PureFfiRule(..)
  , PureFfiMap
  , extractPureFfiRules
  , hashPureFfiRules
  ) where

import Prelude

import Data.Array as A
import Data.Char (toCharCode)
import Data.Foldable (foldl)
import Data.Map (Map)
import Data.Map as Map
import Data.Maybe (Maybe(..))
import Data.Newtype (unwrap)
import Data.Set as Set
import Data.String as String
import Data.String.CodeUnits as SCU
import Data.Tuple (Tuple(..))
import Pypurs.Hash (sha256Hex)
import PureScript.Backend.Optimizer.CoreFn (Ident(..), ModuleName, Qualified(..))

data PureFfiRule
  = FfiProj { arity :: Int, index :: Int }
  | FfiApply { arity :: Int, fnIndex :: Int, argIndices :: Array Int }
  | FfiApplyEmptyObj { arity :: Int, fnIndex :: Int }

derive instance Eq PureFfiRule

type PureFfiMap = Map (Qualified Ident) PureFfiRule

extractPureFfiRules :: Map ModuleName String -> PureFfiMap
extractPureFfiRules foreignMap =
  foldl addModule Map.empty
    (Map.toUnfoldable foreignMap :: Array (Tuple ModuleName String))
  where
  addModule acc (Tuple mn src) =
    let
      rawLines = map stripCr (String.split (String.Pattern "\n") src)
      isRaw = A.any isRawPragma (A.take 5 rawLines)
      lines_ = A.filter (not <<< isBlankOrComment) rawLines
    in
      if not isRaw || not (A.all isSafeLine lines_) then acc
      else foldl (addDef mn) acc (splitTopDefs lines_)

  addDef mn acc defLines = case parseCurriedDef defLines of
    Nothing -> acc
    Just (Tuple name rule) -> Map.insert (Qualified (Just mn) (Ident name)) rule acc

hashPureFfiRules :: PureFfiMap -> String
hashPureFfiRules rules
  | Map.isEmpty rules = "none"
  | otherwise =
      let
        entries = Map.toUnfoldable rules :: Array (Tuple (Qualified Ident) PureFfiRule)
      in
        sha256Hex (String.joinWith "\n" (A.sort (map renderEntry entries)))
      where
      renderEntry (Tuple (Qualified mbMn (Ident id_)) rule) =
        let
          mnStr = case mbMn of
            Just mn -> unwrap mn
            Nothing -> ""
        in
          mnStr <> "." <> id_ <> "=" <> renderRule rule

      renderRule = case _ of
        FfiProj r -> "P:" <> show r.arity <> ":" <> show r.index
        FfiApply r ->
          "A:" <> show r.arity <> ":" <> show r.fnIndex <> ":"
            <> String.joinWith "," (map show r.argIndices)
        FfiApplyEmptyObj r -> "E:" <> show r.arity <> ":" <> show r.fnIndex

isRawPragma :: String -> Boolean
isRawPragma line =
  let
    t = String.trim line
  in
    t == "# pypurs: raw" || t == "# pypurs:raw"

isBlankOrComment :: String -> Boolean
isBlankOrComment line =
  let
    t = String.trim line
  in
    t == "" || SCU.take 1 t == "#"

-- | Require the module to contain only `def` / `return` / `raise` statements
-- | (no imports, globals, or top-level side effects).
isSafeLine :: String -> Boolean
isSafeLine line =
  let
    t = String.trim line
    ind = indentOf line
  in
    if ind == 0 then hasPrefix "def " t
    else hasPrefix "def " t || hasPrefix "return " t || hasPrefix "raise " t

splitTopDefs :: Array String -> Array (Array String)
splitTopDefs = go [] []
  where
  go acc cur lines_ = case A.uncons lines_ of
    Nothing -> if A.null cur then acc else A.snoc acc cur
    Just { head: l, tail } ->
      if indentOf l == 0 then
        go (if A.null cur then acc else A.snoc acc cur) [ l ] tail
      else
        go acc (A.snoc cur l) tail

-- | Parse a pure single-parameter curried Python def chain:
-- |   def f(p0):
-- |       def _g(p1):
-- |           return p0(p1)
-- |       return _g
parseCurriedDef :: Array String -> Maybe (Tuple String PureFfiRule)
parseCurriedDef lines_ = case A.uncons lines_ of
  Nothing -> Nothing
  Just { head: hdr, tail } -> do
    Tuple fnName p0 <- parseSingleParamDef (String.trim hdr)
    Tuple params body <- peelNestedDefs [ p0 ] tail
    let arity = A.length params
    if arity < 1 || Set.size (Set.fromFoldable params) /= arity then Nothing
    else map (Tuple fnName) (parseReturnBody params arity body)

peelNestedDefs :: Array String -> Array String -> Maybe (Tuple (Array String) String)
peelNestedDefs params rest = case rest of
  [ retLine ] -> do
    expr <- stripPrefix "return " (String.trim retLine)
    Just (Tuple params (String.trim expr))
  _ -> case A.uncons rest of
    Nothing -> Nothing
    Just { head: innerHdr, tail: mid } -> case A.unsnoc mid of
      Nothing -> Nothing
      Just { init, last: outerRet } -> do
        Tuple innerName pNext <- parseSingleParamDef (String.trim innerHdr)
        retIdent <- stripPrefix "return " (String.trim outerRet)
        if String.trim retIdent /= innerName then Nothing
        else peelNestedDefs (A.snoc params pNext) init

parseSingleParamDef :: String -> Maybe (Tuple String String)
parseSingleParamDef line = do
  rest <- stripPrefix "def " line
  openIx <- SCU.indexOf (String.Pattern "(") rest
  closeIx <- SCU.indexOf (String.Pattern ")") rest
  let
    fnName = String.trim (SCU.take openIx rest)
    param = String.trim (SCU.slice (openIx + 1) closeIx rest)
    after = String.trim (SCU.drop (closeIx + 1) rest)
  if isPyIdent fnName && isPyIdent param && after == ":" then Just (Tuple fnName param)
  else Nothing

parseReturnBody :: Array String -> Int -> String -> Maybe PureFfiRule
parseReturnBody params arity body
  | Just idx <- A.elemIndex body params =
      Just (FfiProj { arity, index: idx })
  | otherwise = do
      openIx <- SCU.indexOf (String.Pattern "(") body
      let fnName = String.trim (SCU.take openIx body)
      fnIdx <- A.elemIndex fnName params
      let callChain = String.trim (SCU.drop openIx body)
      if callChain == "({})" || callChain == "(None)" then
        Just (FfiApplyEmptyObj { arity, fnIndex: fnIdx })
      else do
        argNames <- parseCurriedArgs callChain []
        argIdxs <- traverseIndex argNames params
        let allUsed = A.cons fnIdx argIdxs
        if A.null argIdxs || Set.size (Set.fromFoldable allUsed) /= A.length allUsed then
          Nothing
        else
          Just (FfiApply { arity, fnIndex: fnIdx, argIndices: argIdxs })

parseCurriedArgs :: String -> Array String -> Maybe (Array String)
parseCurriedArgs s acc
  | s == "" = Just acc
  | SCU.take 1 s /= "(" = Nothing
  | otherwise = do
      closeIx <- SCU.indexOf (String.Pattern ")") s
      let
        arg = String.trim (SCU.slice 1 closeIx s)
        rest = String.trim (SCU.drop (closeIx + 1) s)
      if isPyIdent arg then parseCurriedArgs rest (A.snoc acc arg)
      else Nothing

traverseIndex :: Array String -> Array String -> Maybe (Array Int)
traverseIndex names params = go 0 []
  where
  go i acc = case A.index names i of
    Nothing -> Just acc
    Just n -> case A.elemIndex n params of
      Nothing -> Nothing
      Just idx -> go (i + 1) (A.snoc acc idx)

indentOf :: String -> Int
indentOf s = go 0 (SCU.length s)
  where
  go i len
    | i >= len = i
    | SCU.charAt i s == Just ' ' = go (i + 1) len
    | otherwise = i

stripCr :: String -> String
stripCr s =
  let
    n = SCU.length s
  in
    if n > 0 && SCU.drop (n - 1) s == "\r" then SCU.take (n - 1) s else s

isPyIdent :: String -> Boolean
isPyIdent s =
  let
    len = SCU.length s
  in
    len > 0 && case SCU.charAt 0 s of
      Just c0 -> isIdentStart c0 && go 1 len
      Nothing -> false
  where
  go i len
    | i >= len = true
    | otherwise = case SCU.charAt i s of
        Just c -> isIdentPart c && go (i + 1) len
        Nothing -> false

isIdentStart :: Char -> Boolean
isIdentStart c =
  let
    n = toCharCode c
  in
    (n >= 65 && n <= 90) || (n >= 97 && n <= 122) || c == '_'

isIdentPart :: Char -> Boolean
isIdentPart c =
  let
    n = toCharCode c
  in
    isIdentStart c || (n >= 48 && n <= 57)

hasPrefix :: String -> String -> Boolean
hasPrefix p s = SCU.take (SCU.length p) s == p

stripPrefix :: String -> String -> Maybe String
stripPrefix p s =
  let
    plen = SCU.length p
  in
    if SCU.take plen s == p then Just (SCU.drop plen s) else Nothing
