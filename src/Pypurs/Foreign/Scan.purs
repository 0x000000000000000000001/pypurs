-- | Scan idiomatic Python 3.12+ FFI files for top-level defs, async defs,
-- | multi-line signatures, constants, `@pypurs_export("...")` aliases,
-- | and `# pypurs: raw` pragmas.
module Pypurs.Foreign.Scan
  ( PyFfiKind(..)
  , PyFfiExport
  , PyFfiFileInfo
  , scanPyFfi
  ) where

import Prelude

import Data.Array as Array
import Data.Foldable (foldl)
import Data.Map (Map)
import Data.Map as Map
import Data.Maybe (Maybe(..), fromMaybe)
import Data.String as String
import Data.String.CodeUnits as SCU
import Data.String.Pattern (Pattern(..))

data PyFfiKind
  = PyFfiDef Int
  | PyFfiAsyncDef Int
  | PyFfiConst

derive instance Eq PyFfiKind

type PyFfiExport =
  { pyName :: String
  , psName :: String
  , kind :: PyFfiKind
  }

type PyFfiFileInfo =
  { isRaw :: Boolean
  , exports :: Map String PyFfiExport
  }

type PendingDef =
  { isAsync :: Boolean
  , pyName :: String
  , psName :: String
  , buf :: String
  }

type ScanState =
  { pendingAlias :: Maybe String
  , pendingDef :: Maybe PendingDef
  , exports :: Map String PyFfiExport
  }

-- | Parse top-level declarations in a `.py` FFI source file.
scanPyFfi :: String -> PyFfiFileInfo
scanPyFfi source =
  let
    lines = String.split (Pattern "\n") source
    isRaw = Array.any isRawPragma (Array.take 5 lines)
    initSt = { pendingAlias: Nothing, pendingDef: Nothing, exports: Map.empty }
    result = foldl step initSt lines
  in
    { isRaw, exports: result.exports }

isRawPragma :: String -> Boolean
isRawPragma line =
  let
    t = String.trim line
  in
    t == "# pypurs: raw" || t == "# pypurs:raw"

step :: ScanState -> String -> ScanState
step st rawLine =
  let
    line = stripCr rawLine
  in
    case st.pendingDef of
      Just pd -> continueDef st pd line
      Nothing -> stepTopLevel st line

continueDef :: ScanState -> PendingDef -> String -> ScanState
continueDef st pd line =
  let
    combined = pd.buf <> " " <> stripComment line
  in
    case extractParamSlice combined of
      Nothing -> st { pendingDef = Just (pd { buf = combined }) }
      Just slice ->
        let
          arity = countParams slice
          kind = if pd.isAsync then PyFfiAsyncDef arity else PyFfiDef arity
          entry = { pyName: pd.pyName, psName: pd.psName, kind }
        in
          st { pendingDef = Nothing, exports = Map.insert pd.psName entry st.exports }

stepTopLevel :: ScanState -> String -> ScanState
stepTopLevel st line
  | SCU.take 1 line == " " || SCU.take 1 line == "\t" || String.trim line == "" = st
  | SCU.take 1 line == "#" = st
  | otherwise = case parseExportDecorator line of
      Just alias -> st { pendingAlias = Just alias }
      Nothing -> case parseDefStart line of
        Just { isAsync, pyName, afterParen } ->
          let
            psName = fromMaybe pyName st.pendingAlias
            cleaned = stripComment afterParen
          in
            case extractParamSlice cleaned of
              Just slice ->
                let
                  arity = countParams slice
                  kind = if isAsync then PyFfiAsyncDef arity else PyFfiDef arity
                  entry = { pyName, psName, kind }
                in
                  st { pendingAlias = Nothing, exports = Map.insert psName entry st.exports }
              Nothing ->
                st
                  { pendingAlias = Nothing
                  , pendingDef = Just { isAsync, pyName, psName, buf: cleaned }
                  }
        Nothing -> case parseConstLine line of
          Just pyName ->
            let
              psName = fromMaybe pyName st.pendingAlias
              entry = { pyName, psName, kind: PyFfiConst }
            in
              st { pendingAlias = Nothing, exports = Map.insert psName entry st.exports }
          Nothing -> st { pendingAlias = Nothing }

stripCr :: String -> String
stripCr s =
  let
    n = SCU.length s
  in
    if n > 0 && SCU.drop (n - 1) s == "\r" then SCU.take (n - 1) s else s

stripComment :: String -> String
stripComment s = case String.indexOf (Pattern "#") s of
  Just idx -> SCU.take idx s
  Nothing -> s

parseExportDecorator :: String -> Maybe String
parseExportDecorator line =
  case String.stripPrefix (Pattern "@pypurs_export(") (String.trim line) of
    Nothing -> Nothing
    Just rest -> extractQuoted rest

extractQuoted :: String -> Maybe String
extractQuoted s =
  let
    t = String.trim s
    q = SCU.take 1 t
  in
    if q /= "\"" && q /= "'" then Nothing
    else
      let
        body = SCU.drop 1 t
      in
        case String.indexOf (Pattern q) body of
          Nothing -> Nothing
          Just idx -> Just (SCU.take idx body)

parseDefStart :: String -> Maybe { isAsync :: Boolean, pyName :: String, afterParen :: String }
parseDefStart line =
  case String.stripPrefix (Pattern "async def ") line of
    Just rest -> splitDefHeader true rest
    Nothing -> case String.stripPrefix (Pattern "def ") line of
      Just rest -> splitDefHeader false rest
      Nothing -> Nothing

splitDefHeader
  :: Boolean -> String -> Maybe { isAsync :: Boolean, pyName :: String, afterParen :: String }
splitDefHeader isAsync rest = do
  openParen <- String.indexOf (Pattern "(") rest
  let
    rawName = String.trim (SCU.take openParen rest)
    pyName = case String.indexOf (Pattern "[") rawName of
      Just br -> String.trim (SCU.take br rawName)
      Nothing -> rawName
  if pyName == "" then Nothing
  else Just { isAsync, pyName, afterParen: SCU.drop (openParen + 1) rest }

-- | Return the substring inside `(...)` once the closing `)` at depth 0 is found.
extractParamSlice :: String -> Maybe String
extractParamSlice s = go 0 0
  where
  chars = SCU.toCharArray s
  go idx depth = case Array.index chars idx of
    Nothing -> Nothing
    Just c
      | c == ')' && depth == 0 -> Just (SCU.take idx s)
      | c == '(' || c == '[' || c == '{' -> go (idx + 1) (depth + 1)
      | c == ')' || c == ']' || c == '}' -> go (idx + 1) (max 0 (depth - 1))
      | otherwise -> go (idx + 1) depth

countParams :: String -> Int
countParams slice =
  let
    parts = splitTopCommas slice
    isRealParam p =
      let
        t = String.trim p
      in
        t /= "" && t /= "/" && t /= "*"
  in
    Array.length (Array.filter isRealParam parts)

splitTopCommas :: String -> Array String
splitTopCommas s = go 0 0 0 []
  where
  chars = SCU.toCharArray s
  go idx depth start acc = case Array.index chars idx of
    Nothing -> Array.snoc acc (SCU.drop start s)
    Just c
      | c == ',' && depth == 0 ->
          go (idx + 1) 0 (idx + 1) (Array.snoc acc (SCU.slice start idx s))
      | c == '(' || c == '[' || c == '{' -> go (idx + 1) (depth + 1) start acc
      | c == ')' || c == ']' || c == '}' -> go (idx + 1) (max 0 (depth - 1)) start acc
      | otherwise -> go (idx + 1) depth start acc

parseConstLine :: String -> Maybe String
parseConstLine line =
  if
    String.contains (Pattern "=") line
      && not (SCU.take 4 line == "from")
      && not (SCU.take 6 line == "import")
      && not (SCU.take 5 line == "class")
      && not (SCU.take 1 line == "@") then
    let
      beforeEq = case String.indexOf (Pattern "=") line of
        Just idx -> String.trim (SCU.take idx line)
        Nothing -> ""
      name = case String.indexOf (Pattern ":") beforeEq of
        Just idx -> String.trim (SCU.take idx beforeEq)
        Nothing -> beforeEq
    in
      if isSimplePyIdent name then Just name else Nothing
  else Nothing

isSimplePyIdent :: String -> Boolean
isSimplePyIdent s =
  s /= "" && Array.all isIdentChar (SCU.toCharArray s)
  where
  isIdentChar c =
    (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_'
