-- | Python 3.12+ literal and operator formatting helpers.
module Pypurs.Printer.Literals
  ( printFloat
  , printUnaryOp
  , printBinaryOp
  , pyStringLit
  ) where

import Prelude

import Data.Array as Array
import Data.Enum (fromEnum)
import Data.Int (hexadecimal, toStringAs)
import Data.Number as Number
import Data.String as String
import Data.String.CodePoints (CodePoint)
import Data.String.CodePoints as SCP
import Data.String.CodeUnits as SCU
import Data.String.Pattern (Pattern(..))
import Pypurs.PyAst (PyBinaryOp(..), PyUnaryOp(..))

printFloat :: Number -> String
printFloat x
  | Number.isNaN x = "float('nan')"
  | x == Number.infinity = "float('inf')"
  | x == negate Number.infinity = "float('-inf')"
  | x == 0.0 && (1.0 / x) < 0.0 = "(-0.0)"
  | otherwise =
      let
        s = show x
      in
        if
          String.contains (Pattern ".") s || String.contains (Pattern "e") s
            || String.contains (Pattern "E") s then s
        else s <> ".0"

printUnaryOp :: PyUnaryOp -> String
printUnaryOp = case _ of
  PyNot -> "not "
  PyNeg -> "-"
  PyPos -> "+"
  PyBitNot -> "~"

printBinaryOp :: PyBinaryOp -> String
printBinaryOp = case _ of
  PyAdd -> "+"
  PySub -> "-"
  PyMul -> "*"
  PyDiv -> "/"
  PyFloorDiv -> "//"
  PyMod -> "%"
  PyEq -> "=="
  PyNeq -> "!="
  PyLt -> "<"
  PyLte -> "<="
  PyGt -> ">"
  PyGte -> ">="
  PyAnd -> "and"
  PyOr -> "or"
  PyBitAnd -> "&"
  PyBitOr -> "|"
  PyBitXor -> "^"
  PyShl -> "<<"
  PyShr -> ">>"
  PyIs -> "is"
  PyIsNot -> "is not"
  PyIn -> "in"
  PyNotIn -> "not in"

pyStringLit :: String -> String
pyStringLit s = "\"" <> String.joinWith "" (map escapePyCp (SCP.toCodePointArray s)) <> "\""

escapePyCp :: CodePoint -> String
escapePyCp cp =
  let
    code = fromEnum cp
  in
    case code of
      92 -> "\\\\"
      34 -> "\\\""
      10 -> "\\n"
      13 -> "\\r"
      9 -> "\\t"
      _
        | code < 32 || code == 127 -> "\\x" <> padHex 2 code
        | (code >= 0xD800 && code <= 0xDFFF) || isInvisibleUnicodeWs code ->
            "\\u" <> padHex 4 code
        | code > 0xFFFF -> "\\U" <> padHex 8 code
        | otherwise -> SCP.singleton cp

isInvisibleUnicodeWs :: Int -> Boolean
isInvisibleUnicodeWs code =
  code == 0x00A0
    || code == 0x1680
    || (code >= 0x2000 && code <= 0x200A)
    || code == 0x2028
    || code == 0x2029
    || code == 0x202F
    || code == 0x205F
    || code == 0x3000
    || code == 0xFEFF

padHex :: Int -> Int -> String
padHex width n =
  let
    h = toStringAs hexadecimal n
    pad = max 0 (width - SCU.length h)
  in
    String.joinWith "" (Array.replicate pad "0") <> h
