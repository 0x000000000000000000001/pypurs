-- | General, semantics-preserving Python 3.12+ intrinsics for Data.Array and Data.Array.ST.
module Pypurs.CodeGen.Intrinsics.Array
  ( matchArrayPure
  , matchArrayUncurried
  , matchArrayStEffect
  , isMaybeCtor
  , peelVar
  ) where

import Prelude

import Data.Array as Array
import Data.Maybe (Maybe(..))
import Data.Newtype (unwrap)
import Data.Tuple (Tuple(..))
import Pypurs.CodeGen.Convert.Env (CodegenEnv(..), genFresh, localVar)
import Pypurs.CodeGen.Intrinsics.ArrayLoops
  ( ArrayCallbacks
  , Lowered
  , emitAnyAllArray
  , emitArrayMap
  , emitConcat
  , emitFilterArray
  , emitFoldlArray
  , emitFoldrArray
  , emitMapWithIndexArray
  , emitZipWithArray
  )
import Pypurs.CodeGen.Intrinsics.String (bindIfComplex, lookupMaybeTag)
import Pypurs.PyAst (PyBinaryOp(..), PyExpr(..), PyStmt(..))
import PureScript.Backend.Optimizer.Codegen.Tco (TcoExpr(..))
import PureScript.Backend.Optimizer.CoreFn (Ident(..), ModuleName(..), Qualified(..))
import PureScript.Backend.Optimizer.Syntax (BackendSyntax(..))

peelVar :: CodegenEnv -> TcoExpr -> Maybe (Tuple String String)
peelVar env@(CodegenEnv e) = case _ of
  TcoExpr _ (Typed _ inner) -> peelVar env inner
  TcoExpr _ (Var (Qualified (Just (ModuleName m)) (Ident f))) -> Just (Tuple m f)
  TcoExpr _ (Var (Qualified Nothing (Ident f))) -> Just (Tuple (unwrap e.currentModule) f)
  TcoExpr _ (CtorSaturated (Qualified (Just (ModuleName m)) (Ident f)) _ _ _ []) ->
    Just (Tuple m f)
  TcoExpr _ (CtorSaturated (Qualified Nothing (Ident f)) _ _ _ []) ->
    Just (Tuple (unwrap e.currentModule) f)
  _ -> Nothing

isMaybeCtor :: CodegenEnv -> TcoExpr -> String -> Maybe Int
isMaybeCtor env expr ctorName = case peelVar env expr of
  Just (Tuple "Data.Maybe" name) | name == ctorName ->
    Just (lookupMaybeTag env ctorName (if ctorName == "Just" then 1 else 0))
  _ -> Nothing

matchArrayPure
  :: CodegenEnv -> ArrayCallbacks -> String -> String -> Array TcoExpr -> Maybe Lowered
matchArrayPure env cb modName fnName args = case modName, fnName, args of
  "Data.Array", "length", [ xs ] ->
    Just (let rx = cb.lowerExpr env xs in rx { expr = PyCall (PyRaw "len") [ rx.expr ] })
  "Data.Array", "snoc", [ xs, x ] ->
    let
      rxs = cb.lowerExpr env xs
      rx = cb.lowerExpr rxs.env x
    in
      Just
        { stmts: rxs.stmts <> rx.stmts
        , expr: PyBinary PyAdd rxs.expr (PyList [ rx.expr ])
        , env: rx.env
        }
  "Data.Array", "reverse", [ xs ] ->
    let
      rx = cb.lowerExpr env xs
      revSlice = PyCall (PyRaw "slice") [ PyNone, PyNone, PyInt (-1) ]
    in
      Just { stmts: rx.stmts, expr: PyIndex rx.expr revSlice, env: rx.env }
  "Data.Array", "concat", [ xss ] -> Just (emitConcat env cb xss)
  "Data.Functor", "arrayMap", [ f, xs ] -> Just (emitArrayMap env cb f xs)
  "Data.FunctorWithIndex", "mapWithIndexArray", [ f, xs ] -> Just
    (emitMapWithIndexArray env cb f xs)
  "Data.Foldable", "foldlArray", [ f, init, xs ] -> Just (emitFoldlArray env cb f init xs)
  "Data.Foldable", "foldrArray", [ f, init, xs ] -> Just (emitFoldrArray env cb f init xs)
  _, _, _ -> Nothing

matchArrayUncurried
  :: CodegenEnv -> ArrayCallbacks -> String -> String -> Array TcoExpr -> Maybe Lowered
matchArrayUncurried env cb modName fnName args = case modName, fnName, args of
  "Data.Array", "rangeImpl", [ a, b ] ->
    let
      ra = cb.lowerExpr env a
      rb = cb.lowerExpr ra.env b
      Tuple av env1 = bindIfComplex "lo" ra.expr rb.env
      Tuple bv env2 = bindIfComplex "hi" rb.expr env1
      rangeUp = PyCall (PyRaw "list")
        [ PyCall (PyRaw "range") [ av.expr, PyBinary PyAdd bv.expr (PyInt 1) ] ]
      rangeDn = PyCall (PyRaw "list")
        [ PyCall (PyRaw "range") [ av.expr, PyBinary PySub bv.expr (PyInt 1), PyInt (-1) ] ]
    in
      Just
        { stmts: ra.stmts <> rb.stmts <> av.stmts <> bv.stmts
        , expr: PyTernary (PyBinary PyLte av.expr bv.expr) rangeUp rangeDn
        , env: env2
        }
  "Data.Array", "replicateImpl", [ n, x ] ->
    let
      rn = cb.lowerExpr env n
      rx = cb.lowerExpr rn.env x
      Tuple nv env1 = bindIfComplex "n" rn.expr rx.env
      rep = PyTernary (PyBinary PyGt nv.expr (PyInt 0))
        (PyBinary PyMul (PyList [ rx.expr ]) nv.expr)
        (PyList [])
    in
      Just { stmts: rn.stmts <> rx.stmts <> nv.stmts, expr: rep, env: env1 }
  "Data.Array", "indexImpl", [ justE, nothingE, xsE, iE ] ->
    Just (emitIndexedMaybe env cb justE nothingE iE xsE)
  "Data.Array", "unsafeIndexImpl", [ xsE, iE ] ->
    let
      rxs = cb.lowerExpr env xsE
      ri = cb.lowerExpr rxs.env iE
    in
      Just { stmts: rxs.stmts <> ri.stmts, expr: PyIndex rxs.expr ri.expr, env: ri.env }
  "Data.Array", "sliceImpl", [ sE, eE, xsE ] ->
    let
      rs = cb.lowerExpr env sE
      re = cb.lowerExpr rs.env eE
      rxs = cb.lowerExpr re.env xsE
    in
      Just
        { stmts: rs.stmts <> re.stmts <> rxs.stmts
        , expr: PyIndex rxs.expr (PyCall (PyRaw "slice") [ rs.expr, re.expr ])
        , env: rxs.env
        }
  "Data.Array", "filterImpl", [ pE, xsE ] -> Just (emitFilterArray env cb pE xsE)
  "Data.Array", "anyImpl", [ pE, xsE ] -> Just (emitAnyAllArray env cb true pE xsE)
  "Data.Array", "allImpl", [ pE, xsE ] -> Just (emitAnyAllArray env cb false pE xsE)
  "Data.Array", "zipWithImpl", [ fE, xsE, ysE ] -> Just (emitZipWithArray env cb fE xsE ysE)
  _, _, _ -> Nothing

matchArrayStEffect
  :: CodegenEnv -> ArrayCallbacks -> String -> String -> Array TcoExpr -> Maybe Lowered
matchArrayStEffect env cb modName fnName args = case modName, fnName, args of
  "Data.Array.ST", "new", [] -> Just { stmts: [], expr: PyList [], env }
  "Data.Array.ST", "thawImpl", [ xs ] -> Just (copyList env cb xs)
  "Data.Array.ST", "freezeImpl", [ xs ] -> Just (copyList env cb xs)
  "Data.Array.ST", "cloneImpl", [ xs ] -> Just (copyList env cb xs)
  "Data.Array.ST", "unsafeFreezeImpl", [ xs ] -> Just (cb.lowerExpr env xs)
  "Data.Array.ST", "unsafeThawImpl", [ xs ] -> Just (cb.lowerExpr env xs)
  "Data.Array.ST", "lengthImpl", [ xs ] ->
    Just (let r = cb.lowerExpr env xs in r { expr = PyCall (PyRaw "len") [ r.expr ] })
  "Data.Array.ST", "peekImpl", [ justE, nothingE, iE, xsE ] ->
    Just (emitIndexedMaybe env cb justE nothingE iE xsE)
  "Data.Array.ST", "pokeImpl", [ iE, vE, xsE ] ->
    Just (emitStPoke env cb iE vE xsE)
  "Data.Array.ST", "pushImpl", [ vE, xsE ] ->
    let
      rv = cb.lowerExpr env vE
      rxs = cb.lowerExpr rv.env xsE
      Tuple xsv env1 = bindIfComplex "arr" rxs.expr rxs.env
      appendStmt = PyExprStmt (PyCall (PyAttr xsv.expr "append") [ rv.expr ])
    in
      Just
        { stmts: rv.stmts <> rxs.stmts <> xsv.stmts <> [ appendStmt ]
        , expr: PyCall (PyRaw "len") [ xsv.expr ]
        , env: env1
        }
  "Data.Array.ST", "pushAllImpl", [ itemsE, xsE ] ->
    let
      rit = cb.lowerExpr env itemsE
      rxs = cb.lowerExpr rit.env xsE
      Tuple xsv env1 = bindIfComplex "arr" rxs.expr rxs.env
      extStmt = PyExprStmt (PyCall (PyAttr xsv.expr "extend") [ rit.expr ])
    in
      Just
        { stmts: rit.stmts <> rxs.stmts <> xsv.stmts <> [ extStmt ]
        , expr: PyCall (PyRaw "len") [ xsv.expr ]
        , env: env1
        }
  "Data.Array.ST", "popImpl", [ justE, nothingE, xsE ] ->
    Just (emitStPop env cb justE nothingE xsE)
  "Data.Array.ST.Partial", "peekImpl", [ iE, xsE ] ->
    Just (emitStPartialPeek env cb iE xsE)
  "Data.Array.ST.Partial", "peek", [ _, iE, xsE ] ->
    Just (emitStPartialPeek env cb iE xsE)
  "Data.Array.ST.Partial", "pokeImpl", [ iE, vE, xsE ] ->
    Just (emitStPartialPoke env cb iE vE xsE)
  "Data.Array.ST.Partial", "poke", [ _, iE, vE, xsE ] ->
    Just (emitStPartialPoke env cb iE vE xsE)
  _, _, _ -> Nothing

copyList :: CodegenEnv -> ArrayCallbacks -> TcoExpr -> Lowered
copyList env cb xs =
  let
    r = cb.lowerExpr env xs
  in
    r { expr = PyCall (PyAttr r.expr "copy") [] }

emitStPartialPeek :: CodegenEnv -> ArrayCallbacks -> TcoExpr -> TcoExpr -> Lowered
emitStPartialPeek env cb iE xsE =
  let
    ri = cb.lowerExpr env iE
    rxs = cb.lowerExpr ri.env xsE
  in
    if Array.null rxs.stmts then
      { stmts: ri.stmts, expr: PyIndex rxs.expr ri.expr, env: rxs.env }
    else
      let
        Tuple iv env1 = bindIfComplex "idx" ri.expr rxs.env
      in
        { stmts: ri.stmts <> iv.stmts <> rxs.stmts, expr: PyIndex rxs.expr iv.expr, env: env1 }

emitStPartialPoke :: CodegenEnv -> ArrayCallbacks -> TcoExpr -> TcoExpr -> TcoExpr -> Lowered
emitStPartialPoke env cb iE vE xsE =
  let
    ri = cb.lowerExpr env iE
    rv = cb.lowerExpr ri.env vE
    rxs = cb.lowerExpr rv.env xsE
  in
    if Array.null rv.stmts && Array.null rxs.stmts then
      { stmts: ri.stmts <> [ PyAssign (PyIndex rxs.expr ri.expr) rv.expr ]
      , expr: PyUnit
      , env: rxs.env
      }
    else
      let
        Tuple iv env1 = bindIfComplex "idx" ri.expr rxs.env
        Tuple vv env2 = bindIfComplex "val" rv.expr env1
      in
        { stmts: ri.stmts <> iv.stmts <> rv.stmts <> vv.stmts <> rxs.stmts <>
            [ PyAssign (PyIndex rxs.expr iv.expr) vv.expr ]
        , expr: PyUnit
        , env: env2
        }

emitIndexedMaybe
  :: CodegenEnv -> ArrayCallbacks -> TcoExpr -> TcoExpr -> TcoExpr -> TcoExpr -> Lowered
emitIndexedMaybe env cb justE nothingE iE xsE =
  let
    ri = cb.lowerExpr env iE
    rxs = cb.lowerExpr ri.env xsE
    Tuple iv env1 = bindIfComplex "idx" ri.expr rxs.env
    Tuple xsv env2 = bindIfComplex "arr" rxs.expr env1
    inBounds = PyBinary PyAnd (PyBinary PyLte (PyInt 0) iv.expr)
      (PyBinary PyLt iv.expr (PyCall (PyRaw "len") [ xsv.expr ]))
    elemExpr = PyIndex xsv.expr iv.expr
  in
    case isMaybeCtor env justE "Just", isMaybeCtor env nothingE "Nothing" of
      Just justTag, Just nothingTag ->
        { stmts: ri.stmts <> rxs.stmts <> iv.stmts <> xsv.stmts
        , expr: PyTernary inBounds (PyTuple [ PyInt justTag, elemExpr ])
            (PyTuple [ PyInt nothingTag ])
        , env: env2
        }
      _, _ ->
        let
          rj = cb.lowerExpr env2 justE
          rn = cb.lowerExpr rj.env nothingE
        in
          { stmts: ri.stmts <> rxs.stmts <> iv.stmts <> xsv.stmts <> rj.stmts <> rn.stmts
          , expr: PyTernary inBounds (PyCall rj.expr [ elemExpr ]) rn.expr
          , env: rn.env
          }

emitStPop :: CodegenEnv -> ArrayCallbacks -> TcoExpr -> TcoExpr -> TcoExpr -> Lowered
emitStPop env cb justE nothingE xsE =
  let
    rxs = cb.lowerExpr env xsE
    Tuple xsv env1 = bindIfComplex "arr" rxs.expr rxs.env
    popCall = PyCall (PyAttr xsv.expr "pop") []
  in
    case isMaybeCtor env justE "Just", isMaybeCtor env nothingE "Nothing" of
      Just justTag, Just nothingTag ->
        { stmts: rxs.stmts <> xsv.stmts
        , expr: PyTernary xsv.expr (PyTuple [ PyInt justTag, popCall ])
            (PyTuple [ PyInt nothingTag ])
        , env: env1
        }
      _, _ ->
        let
          rj = cb.lowerExpr env1 justE
          rn = cb.lowerExpr rj.env nothingE
        in
          { stmts: rxs.stmts <> xsv.stmts <> rj.stmts <> rn.stmts
          , expr: PyTernary xsv.expr (PyCall rj.expr [ popCall ]) rn.expr
          , env: rn.env
          }

emitStPoke :: CodegenEnv -> ArrayCallbacks -> TcoExpr -> TcoExpr -> TcoExpr -> Lowered
emitStPoke env cb iE vE xsE =
  let
    ri = cb.lowerExpr env iE
    rv = cb.lowerExpr ri.env vE
    rxs = cb.lowerExpr rv.env xsE
    Tuple iv env1 = bindIfComplex "idx" ri.expr rxs.env
    Tuple xsv env2 = bindIfComplex "arr" rxs.expr env1
    Tuple okId env3 = genFresh "poke" env2
    inBounds = PyBinary PyAnd (PyBinary PyLte (PyInt 0) iv.expr)
      (PyBinary PyLt iv.expr (PyCall (PyRaw "len") [ xsv.expr ]))
    ifStmt = PyIf inBounds
      [ PyAssign (PyIndex xsv.expr iv.expr) rv.expr
      , PyAssign (localVar okId) (PyBool true)
      ]
      [ PyAssign (localVar okId) (PyBool false) ]
  in
    { stmts: ri.stmts <> rv.stmts <> rxs.stmts <> iv.stmts <> xsv.stmts <> [ ifStmt ]
    , expr: localVar okId
    , env: env3
    }
