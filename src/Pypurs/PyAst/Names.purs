-- | Valid Python 3.12+ identifier escaping, keyword protection, and injective module mangling.
module Pypurs.PyAst.Names
  ( escapeIdent
  , escapeIdentStr
  , mangleModuleName
  , mangleForeignModuleName
  , mangleCtorClassName
  , isPythonReserved
  ) where

import Prelude

import Data.Char (toCharCode)
import Data.Int (toStringAs, hexadecimal)
import Data.Maybe (Maybe(..))
import Data.Set (Set)
import Data.Set as Set
import Data.String as String
import Data.String.CodeUnits as SCU
import Data.String.Pattern (Pattern(..), Replacement(..))
import PureScript.Backend.Optimizer.CoreFn (Ident(..), ModuleName(..))

escapeIdent :: Ident -> String
escapeIdent (Ident s) = escapeIdentStr s

escapeIdentStr :: String -> String
escapeIdentStr raw =
  let
    sanitized = sanitizeChars raw
    prefixed =
      if startsWithDigit sanitized || sanitized == "" then "_n" <> sanitized
      else sanitized
  in
    if isDunder prefixed || isPythonReserved prefixed then prefixed <> "_ps"
    else if endsWith "_ps" prefixed then prefixed <> "_"
    else prefixed

sanitizeChars :: String -> String
sanitizeChars s =
  String.joinWith "" (map sanitizeChar (SCU.toCharArray s))
  where
  sanitizeChar c
    | isAsciiIdentChar c = SCU.singleton c
    | c == '\'' = "_p"
    | c == '$' = "_d"
    | otherwise = "_x" <> toStringAs hexadecimal (toCharCode c) <> "_"

isAsciiIdentChar :: Char -> Boolean
isAsciiIdentChar c =
  let
    code = toCharCode c
  in
    (code >= 65 && code <= 90)
      || (code >= 97 && code <= 122)
      || (code >= 48 && code <= 57)
      || code == 95

startsWithDigit :: String -> Boolean
startsWithDigit s = case SCU.charAt 0 s of
  Nothing -> false
  Just c ->
    let
      code = toCharCode c
    in
      code >= 48 && code <= 57

endsWith :: String -> String -> Boolean
endsWith suffix s =
  let
    sLen = SCU.length s
    sufLen = SCU.length suffix
  in
    sLen >= sufLen && SCU.drop (sLen - sufLen) s == suffix

isDunder :: String -> Boolean
isDunder s =
  SCU.length s >= 4 && SCU.take 2 s == "__" && endsWith "__" s

-- | Injective Python module name inside `_ps` package: `Data.Array` -> `m_Data__Array`.
mangleModuleName :: ModuleName -> String
mangleModuleName (ModuleName mn) = "m_" <> mangleDots mn

-- | Injective Python foreign module name inside `_ps` package: `Data.Array` -> `f_Data__Array`.
mangleForeignModuleName :: ModuleName -> String
mangleForeignModuleName (ModuleName mn) = "f_" <> mangleDots mn

-- | Python class name for an ADT constructor inside its defining module.
mangleCtorClassName :: Ident -> String
mangleCtorClassName (Ident s) = "_Ctor_" <> sanitizeChars s

mangleDots :: String -> String
mangleDots s =
  s
    # String.replaceAll (Pattern "_") (Replacement "_u")
    # String.replaceAll (Pattern ".") (Replacement "__")
    # sanitizeChars

isPythonReserved :: String -> Boolean
isPythonReserved name = Set.member name reservedSet

reservedSet :: Set String
reservedSet = Set.fromFoldable
  (pythonKeywords <> pythonSoftAndRuntime <> pythonBuiltinsCore <> pythonBuiltinsExtra)

pythonKeywords :: Array String
pythonKeywords = String.split (Pattern " ")
  ( "False None True and as assert async await break class continue def del elif else except "
      <> "finally for from global if import in is lambda nonlocal not or pass raise return try "
      <> "while with yield"
  )

pythonSoftAndRuntime :: Array String
pythonSoftAndRuntime = String.split (Pattern " ")
  "match case type self cls _rt _ffi _ps Ellipsis NotImplemented"

pythonBuiltinsCore :: Array String
pythonBuiltinsCore = String.split (Pattern " ")
  ( "abs all any ascii bin bool breakpoint bytearray bytes callable chr classmethod compile "
      <> "complex delattr dict dir divmod enumerate eval exec filter float format frozenset "
      <> "getattr globals hasattr hash help hex id input int isinstance issubclass iter len list "
      <> "locals map max memoryview min next object oct open ord pow print property range repr "
      <> "reversed round set setattr slice sorted staticmethod str sum super tuple vars zip"
  )

pythonBuiltinsExtra :: Array String
pythonBuiltinsExtra = String.split (Pattern " ")
  ( "Exception RuntimeError ValueError TypeError KeyError IndexError AttributeError "
      <> "StopIteration ZeroDivisionError NotImplementedError"
  )
