-- | General, semantics-preserving Python 3.12+ intrinsics for canonical PureScript stdlib calls.
module Pypurs.CodeGen.Intrinsics
  ( Lowered
  , IntrinsicCallbacks
  , tryPureIntrinsic
  , tryUncurriedIntrinsic
  , tryUncurriedEffectIntrinsic
  ) where

import Prelude

import Data.Maybe (Maybe(..))
import Data.Tuple (Tuple(..))
import Pypurs.CodeGen.Convert.Env
  ( CodegenEnv(..)
  , genFresh
  , localVar
  , lookupPureWorker
  )
import Pypurs.CodeGen.Intrinsics.String
  ( bindIfComplex
  , emitAsciiFast1
  , emitCharAt
  , emitSlice
  , emitTakeDrop
  , lookupMaybeTag
  )
import Pypurs.PyAst (PyBinaryOp(..), PyExpr(..), PyStmt(..))
import PureScript.Backend.Optimizer.Codegen.Tco (TcoExpr(..))
import PureScript.Backend.Optimizer.CoreFn (Ident(..), ModuleName(..), Qualified(..))
import PureScript.Backend.Optimizer.Syntax (BackendSyntax(..))

type Lowered = { stmts :: Array PyStmt, expr :: PyExpr, env :: CodegenEnv }

type IntrinsicCallbacks =
  { lowerExpr :: CodegenEnv -> TcoExpr -> Lowered
  , lowerMany ::
      CodegenEnv
      -> Array TcoExpr
      -> { stmts :: Array PyStmt, exprs :: Array PyExpr, env :: CodegenEnv }
  }

tryPureIntrinsic
  :: CodegenEnv -> IntrinsicCallbacks -> TcoExpr -> Array TcoExpr -> Maybe Lowered
tryPureIntrinsic env@(CodegenEnv e) cb fn args
  | e.options.devMode = Nothing
  | otherwise = case peelVar fn of
      Just (Tuple modName fnName) -> matchPure env cb modName fnName args
      Nothing -> Nothing

tryUncurriedIntrinsic
  :: CodegenEnv -> IntrinsicCallbacks -> TcoExpr -> Array TcoExpr -> Maybe Lowered
tryUncurriedIntrinsic env@(CodegenEnv e) cb fn args
  | e.options.devMode = Nothing
  | otherwise = case peelVar fn of
      Just (Tuple modName fnName) -> matchUncurried env cb modName fnName args
      Nothing -> Nothing

tryUncurriedEffectIntrinsic
  :: CodegenEnv -> IntrinsicCallbacks -> TcoExpr -> Array TcoExpr -> Maybe Lowered
tryUncurriedEffectIntrinsic env@(CodegenEnv e) cb fn args
  | e.options.devMode = Nothing
  | otherwise = case peelVar fn of
      Just (Tuple modName fnName) -> matchUncurriedEffect env cb modName fnName args
      Nothing -> Nothing

peelVar :: TcoExpr -> Maybe (Tuple String String)
peelVar = case _ of
  TcoExpr _ (Typed _ inner) -> peelVar inner
  TcoExpr _ (Var (Qualified (Just (ModuleName m)) (Ident f))) -> Just (Tuple m f)
  _ -> Nothing

matchPure
  :: CodegenEnv -> IntrinsicCallbacks -> String -> String -> Array TcoExpr -> Maybe Lowered
matchPure env cb modName fnName args = case modName, fnName, args of
  "Data.Show", "showIntImpl", [ x ] ->
    Just (let rx = cb.lowerExpr env x in rx { expr = PyCall (PyRaw "str") [ rx.expr ] })
  "Data.Enum", "toCharCode", [ c ] ->
    Just (let rc = cb.lowerExpr env c in rc { expr = PyCall (PyRaw "ord") [ rc.expr ] })
  "Data.String.CodeUnits", "singleton", [ c ] ->
    Just (cb.lowerExpr env c)
  "Data.String.CodeUnits", "length", [ s ] ->
    Just (emitAsciiFast1 env cb.lowerExpr s "s" (\sv -> PyCall (PyRaw "len") [ sv ]) modName fnName)
  "Data.String.CodeUnits", "charAt", [ i, s ] ->
    Just (emitCharAt env cb.lowerExpr i s)
  "Data.String.CodeUnits", "take", [ n, s ] ->
    Just (emitTakeDrop env cb.lowerExpr true n s)
  "Data.String.CodeUnits", "drop", [ n, s ] ->
    Just (emitTakeDrop env cb.lowerExpr false n s)
  "Data.String.CodeUnits", "slice", [ b, e_, s ] ->
    Just (emitSlice env cb.lowerExpr b e_ s)
  "Data.String.Common", "joinWith", [ sep, xs ] ->
    let
      rs = cb.lowerExpr env sep
      rx = cb.lowerExpr rs.env xs
    in
      Just
        { stmts: rs.stmts <> rx.stmts
        , expr: PyCall (PyAttr rs.expr "join") [ rx.expr ]
        , env: rx.env
        }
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
  "Data.Functor", "arrayMap", [ f, xs ] ->
    let
      rf = cb.lowerExpr env f
      rxs = cb.lowerExpr rf.env xs
    in
      Just
        { stmts: rf.stmts <> rxs.stmts
        , expr: PyCall (PyRaw "list") [ PyCall (PyRaw "map") [ rf.expr, rxs.expr ] ]
        , env: rxs.env
        }
  "Data.Foldable", "foldlArray", [ f, init, xs ] ->
    Just (emitFoldlArray env cb f init xs)
  "Control.Monad.ST.Internal", "run", [ eff ] ->
    Just (let re = cb.lowerExpr env eff in re { expr = PyCall re.expr [] })
  _, _, _ -> Nothing

matchUncurried
  :: CodegenEnv -> IntrinsicCallbacks -> String -> String -> Array TcoExpr -> Maybe Lowered
matchUncurried env cb modName fnName args = case modName, fnName, args of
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
  _, _, _ -> Nothing

matchUncurriedEffect
  :: CodegenEnv -> IntrinsicCallbacks -> String -> String -> Array TcoExpr -> Maybe Lowered
matchUncurriedEffect env cb modName fnName args = case modName, fnName, args of
  "Data.Array.ST", "new", [] -> Just { stmts: [], expr: PyList [], env }
  "Data.Array.ST", "thawImpl", [ xs ] -> Just (copyList env cb xs)
  "Data.Array.ST", "freezeImpl", [ xs ] -> Just (copyList env cb xs)
  "Data.Array.ST", "cloneImpl", [ xs ] -> Just (copyList env cb xs)
  "Data.Array.ST", "unsafeFreezeImpl", [ xs ] -> Just (cb.lowerExpr env xs)
  "Data.Array.ST", "unsafeThawImpl", [ xs ] -> Just (cb.lowerExpr env xs)
  "Data.Array.ST", "lengthImpl", [ xs ] ->
    Just (let r = cb.lowerExpr env xs in r { expr = PyCall (PyRaw "len") [ r.expr ] })
  "Data.Array.ST", "peekImpl", [ justE, nothingE, iE, xsE ] ->
    Just (emitStPeek env cb justE nothingE iE xsE)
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
  _, _, _ -> Nothing

copyList :: CodegenEnv -> IntrinsicCallbacks -> TcoExpr -> Lowered
copyList env cb xs =
  let
    r = cb.lowerExpr env xs
  in
    r { expr = PyCall (PyAttr r.expr "copy") [] }

emitStPeek
  :: CodegenEnv -> IntrinsicCallbacks -> TcoExpr -> TcoExpr -> TcoExpr -> TcoExpr -> Lowered
emitStPeek env cb justE nothingE iE xsE =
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

emitStPoke :: CodegenEnv -> IntrinsicCallbacks -> TcoExpr -> TcoExpr -> TcoExpr -> Lowered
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

emitFoldlArray :: CodegenEnv -> IntrinsicCallbacks -> TcoExpr -> TcoExpr -> TcoExpr -> Lowered
emitFoldlArray env cb f init xs =
  let
    rInit = cb.lowerExpr env init
    rXs = cb.lowerExpr rInit.env xs
    Tuple accId env1 = genFresh "acc" rXs.env
    Tuple itemId env2 = genFresh "item" env1
  in
    case lookupPureWorker env2 f of
      Just { worker, arity: 2 } ->
        let
          stepStmt = PyAssign (localVar accId)
            (PyCall worker [ localVar accId, localVar itemId ])
        in
          { stmts:
              rInit.stmts <> rXs.stmts
                <> [ PyAssign (localVar accId) rInit.expr, PyForIn itemId rXs.expr [ stepStmt ] ]
          , expr: localVar accId
          , env: env2
          }
      _ ->
        let
          rf = cb.lowerExpr env2 f
          Tuple fnv env3 = bindIfComplex "fn" rf.expr rf.env
          stepStmt = PyAssign (localVar accId)
            (PyCall (PyCall fnv.expr [ localVar accId ]) [ localVar itemId ])
        in
          { stmts:
              rInit.stmts <> rXs.stmts <> rf.stmts <> fnv.stmts
                <> [ PyAssign (localVar accId) rInit.expr, PyForIn itemId rXs.expr [ stepStmt ] ]
          , expr: localVar accId
          , env: env3
          }

isMaybeCtor :: CodegenEnv -> TcoExpr -> String -> Maybe Int
isMaybeCtor env expr ctorName = case peelVar expr of
  Just (Tuple "Data.Maybe" name) | name == ctorName ->
    Just (lookupMaybeTag env ctorName (if ctorName == "Just" then 1 else 0))
  _ -> Nothing
