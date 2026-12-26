-- | General ASCII-fast-path / UTF-16-exact string intrinsics for Data.String.CodeUnits.
module Pypurs.CodeGen.Intrinsics.String
  ( StringCallbacks
  , matchStringPure
  , emitAsciiFast1
  , emitCharAt
  , emitTakeDrop
  , emitSlice
  , emitCpTakeDrop
  , emitCpCodePointAt
  , emitCpSplitAt
  , bindIfComplex
  , lookupMaybeTag
  , modVar
  ) where

import Prelude

import Data.Map as Map
import Data.Maybe (Maybe(..))
import Data.Tuple (Tuple(..))
import Pypurs.CodeGen.Convert.Env (CodegenEnv(..), genFresh, localVar)
import Pypurs.PyAst (PyBinaryOp(..), PyExpr(..), PyIdent(..), PyStmt(..))
import PureScript.Backend.Optimizer.Codegen.Tco (TcoExpr)
import PureScript.Backend.Optimizer.CoreFn (Ident(..), ModuleName(..), Qualified(..))

type StringCallbacks =
  CodegenEnv -> TcoExpr -> { stmts :: Array PyStmt, expr :: PyExpr, env :: CodegenEnv }

matchStringPure
  :: CodegenEnv
  -> StringCallbacks
  -> String
  -> String
  -> Array TcoExpr
  -> Maybe { stmts :: Array PyStmt, expr :: PyExpr, env :: CodegenEnv }
matchStringPure env lowerExpr modName fnName args = case modName, fnName, args of
  "Data.String.CodeUnits", "singleton", [ c ] -> Just (lowerExpr env c)
  "Data.String.CodeUnits", "length", [ s ] ->
    Just (emitAsciiFast1 env lowerExpr s "s" (\sv -> PyCall (PyRaw "len") [ sv ]) modName fnName)
  "Data.String.CodeUnits", "charAt", [ i, s ] -> Just (emitCharAt env lowerExpr i s)
  "Data.String.CodeUnits", "take", [ n, s ] -> Just (emitTakeDrop env lowerExpr true n s)
  "Data.String.CodeUnits", "drop", [ n, s ] -> Just (emitTakeDrop env lowerExpr false n s)
  "Data.String.CodeUnits", "slice", [ b, e_, s ] -> Just (emitSlice env lowerExpr b e_ s)
  "Data.String.CodePoints", "length", [ s ] ->
    Just (let rs = lowerExpr env s in rs { expr = PyCall (PyRaw "len") [ rs.expr ] })
  "Data.String.CodePoints", "singleton", [ cp ] ->
    Just (let rc = lowerExpr env cp in rc { expr = PyCall (PyRaw "chr") [ rc.expr ] })
  "Data.String.CodePoints", "take", [ n, s ] -> Just (emitCpTakeDrop env lowerExpr true n s)
  "Data.String.CodePoints", "drop", [ n, s ] -> Just (emitCpTakeDrop env lowerExpr false n s)
  "Data.String.CodePoints", "codePointAt", [ i, s ] -> Just (emitCpCodePointAt env lowerExpr i s)
  "Data.String.CodePoints", "splitAt", [ i, s ] -> Just (emitCpSplitAt env lowerExpr i s)
  "Data.String.CodePoints", "toCodePointArray", [ s ] ->
    Just
      ( let
          rs = lowerExpr env s
        in
          rs { expr = PyCall (PyRaw "list") [ PyCall (PyRaw "map") [ PyRaw "ord", rs.expr ] ] }
      )
  "Data.String.CodePoints", "fromCodePointArray", [ cps ] ->
    Just
      ( let
          rc = lowerExpr env cps
        in
          rc
            { expr = PyCall (PyAttr (PyStr "") "join")
                [ PyCall (PyRaw "map") [ PyRaw "chr", rc.expr ] ]
            }
      )
  "Data.String.Common", "trim", [ s ] ->
    let
      rs = lowerExpr env s
    in
      Just
        { stmts: rs.stmts
        , expr: PyCall (PyAttr rs.expr "strip") [ PyStr ecmaWhitespace ]
        , env: rs.env
        }
  "Data.String.Common", "joinWith", [ sep, xs ] ->
    let
      rs = lowerExpr env sep
      rx = lowerExpr rs.env xs
    in
      Just
        { stmts: rs.stmts <> rx.stmts
        , expr: PyCall (PyAttr rs.expr "join") [ rx.expr ]
        , env: rx.env
        }
  _, _, _ -> Nothing

-- | Exact 25-character ECMAScript WhiteSpace + LineTerminator set (includes U+FEFF BOM,
-- | excludes Python-only U+001C..U+001F and U+0085).
ecmaWhitespace :: String
ecmaWhitespace =
  "\t\n\x000b\x000c\r \x00a0\x1680\x2000\x2001\x2002\x2003\x2004\x2005\x2006\x2007\x2008\x2009\x200a\x2028\x2029\x202f\x205f\x3000\xfeff"

emitAsciiFast1
  :: CodegenEnv
  -> StringCallbacks
  -> TcoExpr
  -> String
  -> (PyExpr -> PyExpr)
  -> String
  -> String
  -> { stmts :: Array PyStmt, expr :: PyExpr, env :: CodegenEnv }
emitAsciiFast1 env lowerExpr sE base fastFn modName fnName =
  let
    rs = lowerExpr env sE
    Tuple sv env1 = bindIfComplex base rs.expr rs.env
    fallback = PyCall (modVar env1 modName fnName) [ sv.expr ]
  in
    { stmts: rs.stmts <> sv.stmts
    , expr: PyTernary (PyCall (PyAttr sv.expr "isascii") []) (fastFn sv.expr) fallback
    , env: env1
    }

emitCharAt
  :: CodegenEnv
  -> StringCallbacks
  -> TcoExpr
  -> TcoExpr
  -> { stmts :: Array PyStmt, expr :: PyExpr, env :: CodegenEnv }
emitCharAt env lowerExpr iE sE =
  let
    ri = lowerExpr env iE
    rs = lowerExpr ri.env sE
    Tuple iv env1 = bindIfComplex "i" ri.expr rs.env
    Tuple sv env2 = bindIfComplex "s" rs.expr env1
    inBounds = PyBinary PyAnd (PyBinary PyLte (PyInt 0) iv.expr)
      (PyBinary PyLt iv.expr (PyCall (PyRaw "len") [ sv.expr ]))
    justTag = lookupMaybeTag env2 "Just" 1
    nothingTag = lookupMaybeTag env2 "Nothing" 0
    fast = PyTernary inBounds (PyTuple [ PyInt justTag, PyIndex sv.expr iv.expr ])
      (PyTuple [ PyInt nothingTag ])
    fallback = PyCall (PyCall (modVar env2 "Data.String.CodeUnits" "charAt") [ iv.expr ])
      [ sv.expr ]
  in
    { stmts: ri.stmts <> rs.stmts <> iv.stmts <> sv.stmts
    , expr: PyTernary (PyCall (PyAttr sv.expr "isascii") []) fast fallback
    , env: env2
    }

emitTakeDrop
  :: CodegenEnv
  -> StringCallbacks
  -> Boolean
  -> TcoExpr
  -> TcoExpr
  -> { stmts :: Array PyStmt, expr :: PyExpr, env :: CodegenEnv }
emitTakeDrop env lowerExpr isTake nE sE =
  let
    rn = lowerExpr env nE
    rs = lowerExpr rn.env sE
    Tuple nv env1 = bindIfComplex "n" rn.expr rs.env
    Tuple sv env2 = bindIfComplex "s" rs.expr env1
    fnName = if isTake then "take" else "drop"
    sliceExpr =
      if isTake then
        PyTernary (PyBinary PyLte nv.expr (PyInt 0)) (PyStr "")
          (PyIndex sv.expr (PyCall (PyRaw "slice") [ PyNone, nv.expr ]))
      else
        PyTernary (PyBinary PyLte nv.expr (PyInt 0)) sv.expr
          (PyIndex sv.expr (PyCall (PyRaw "slice") [ nv.expr, PyNone ]))
    fallback = PyCall (PyCall (modVar env2 "Data.String.CodeUnits" fnName) [ nv.expr ]) [ sv.expr ]
  in
    { stmts: rn.stmts <> rs.stmts <> nv.stmts <> sv.stmts
    , expr: PyTernary (PyCall (PyAttr sv.expr "isascii") []) sliceExpr fallback
    , env: env2
    }

emitSlice
  :: CodegenEnv
  -> StringCallbacks
  -> TcoExpr
  -> TcoExpr
  -> TcoExpr
  -> { stmts :: Array PyStmt, expr :: PyExpr, env :: CodegenEnv }
emitSlice env lowerExpr bE eE sE =
  let
    rb = lowerExpr env bE
    re = lowerExpr rb.env eE
    rs = lowerExpr re.env sE
    Tuple bv env1 = bindIfComplex "b" rb.expr rs.env
    Tuple ev env2 = bindIfComplex "e" re.expr env1
    Tuple sv env3 = bindIfComplex "s" rs.expr env2
    fast = PyIndex sv.expr (PyCall (PyRaw "slice") [ bv.expr, ev.expr ])
    fallback = PyCall
      (PyCall (PyCall (modVar env3 "Data.String.CodeUnits" "slice") [ bv.expr ]) [ ev.expr ])
      [ sv.expr ]
  in
    { stmts: rb.stmts <> re.stmts <> rs.stmts <> bv.stmts <> ev.stmts <> sv.stmts
    , expr: PyTernary (PyCall (PyAttr sv.expr "isascii") []) fast fallback
    , env: env3
    }

lookupMaybeTag :: CodegenEnv -> String -> Int -> Int
lookupMaybeTag (CodegenEnv e) ctorName defTag =
  case Map.lookup (Qualified (Just (ModuleName "Data.Maybe")) (Ident ctorName)) e.ctorMeta of
    Just info -> info.tag
    Nothing -> defTag

emitCpTakeDrop
  :: CodegenEnv
  -> StringCallbacks
  -> Boolean
  -> TcoExpr
  -> TcoExpr
  -> { stmts :: Array PyStmt, expr :: PyExpr, env :: CodegenEnv }
emitCpTakeDrop env lowerExpr isTake nE sE =
  let
    rn = lowerExpr env nE
    rs = lowerExpr rn.env sE
    Tuple nv env1 = bindIfComplex "n" rn.expr rs.env
    Tuple sv env2 = bindIfComplex "s" rs.expr env1
    sliceExpr =
      if isTake then
        PyTernary (PyBinary PyLte nv.expr (PyInt 0)) (PyStr "")
          (PyIndex sv.expr (PyCall (PyRaw "slice") [ PyNone, nv.expr ]))
      else
        PyTernary (PyBinary PyLte nv.expr (PyInt 0)) sv.expr
          (PyIndex sv.expr (PyCall (PyRaw "slice") [ nv.expr, PyNone ]))
  in
    { stmts: rn.stmts <> rs.stmts <> nv.stmts <> sv.stmts
    , expr: sliceExpr
    , env: env2
    }

emitCpCodePointAt
  :: CodegenEnv
  -> StringCallbacks
  -> TcoExpr
  -> TcoExpr
  -> { stmts :: Array PyStmt, expr :: PyExpr, env :: CodegenEnv }
emitCpCodePointAt env lowerExpr iE sE =
  let
    ri = lowerExpr env iE
    rs = lowerExpr ri.env sE
    Tuple iv env1 = bindIfComplex "i" ri.expr rs.env
    Tuple sv env2 = bindIfComplex "s" rs.expr env1
    inBounds = PyBinary PyAnd (PyBinary PyLte (PyInt 0) iv.expr)
      (PyBinary PyLt iv.expr (PyCall (PyRaw "len") [ sv.expr ]))
    justTag = lookupMaybeTag env2 "Just" 1
    nothingTag = lookupMaybeTag env2 "Nothing" 0
    cpVal = PyCall (PyRaw "ord") [ PyIndex sv.expr iv.expr ]
  in
    { stmts: ri.stmts <> rs.stmts <> iv.stmts <> sv.stmts
    , expr: PyTernary inBounds (PyTuple [ PyInt justTag, cpVal ]) (PyTuple [ PyInt nothingTag ])
    , env: env2
    }

emitCpSplitAt
  :: CodegenEnv
  -> StringCallbacks
  -> TcoExpr
  -> TcoExpr
  -> { stmts :: Array PyStmt, expr :: PyExpr, env :: CodegenEnv }
emitCpSplitAt env lowerExpr iE sE =
  let
    ri = lowerExpr env iE
    rs = lowerExpr ri.env sE
    Tuple iv env1 = bindIfComplex "i" ri.expr rs.env
    Tuple sv env2 = bindIfComplex "s" rs.expr env1
    leZero = PyBinary PyLte iv.expr (PyInt 0)
    beforeE = PyTernary leZero (PyStr "")
      (PyIndex sv.expr (PyCall (PyRaw "slice") [ PyNone, iv.expr ]))
    afterE = PyTernary leZero sv.expr
      (PyIndex sv.expr (PyCall (PyRaw "slice") [ iv.expr, PyNone ]))
  in
    { stmts: ri.stmts <> rs.stmts <> iv.stmts <> sv.stmts
    , expr: PyDict [ Tuple "before" beforeE, Tuple "after" afterE ]
    , env: env2
    }

modVar :: CodegenEnv -> String -> String -> PyExpr
modVar (CodegenEnv e) modName fnName =
  let
    targetMod = ModuleName modName
    qual = if e.currentModule == targetMod then Nothing else Just targetMod
  in
    PyVar (Qualified qual (PyUserIdent (Ident fnName)))

bindIfComplex
  :: String -> PyExpr -> CodegenEnv -> Tuple { stmts :: Array PyStmt, expr :: PyExpr } CodegenEnv
bindIfComplex base expr env = case expr of
  PyVar _ -> Tuple { stmts: [], expr } env
  PyInt _ -> Tuple { stmts: [], expr } env
  PyStr _ -> Tuple { stmts: [], expr } env
  PyBool _ -> Tuple { stmts: [], expr } env
  _ ->
    let
      Tuple id_ env' = genFresh base env
    in
      Tuple { stmts: [ PyAssign (localVar id_) expr ], expr: localVar id_ } env'
