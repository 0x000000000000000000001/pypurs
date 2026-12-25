-- | Mandatory Python AST safety pass: flattens expressions whose delimiter
-- | nesting depth exceeds CPython's PEG parser safety margin (`MAXLEVEL = 200`).
-- | Preserves left-to-right strict evaluation order, short-circuit `and`/`or`
-- | and ternary laziness, and lexical closure semantics in both Release and `--dev`.
module Pypurs.PyPass.FlattenDeepExpr
  ( flattenModule
  ) where

import Prelude

import Data.Array as Array
import Data.Foldable (foldl)
import Data.Maybe (Maybe(..), fromMaybe)
import Data.Tuple (Tuple(..))
import Pypurs.PyAst (PyBinaryOp(..), PyExpr(..), PyIdent(..), PyModule, PyStmt(..), PyUnaryOp(..))
import PureScript.Backend.Optimizer.CoreFn (Qualified(..))

maxExprDepth :: Int
maxExprDepth = 60

hoistDepth :: Int
hoistDepth = 35

type FlatRes = { stmts :: Array PyStmt, expr :: PyExpr, nextId :: Int }
type SeqItem = { stmts :: Array PyStmt, expr :: PyExpr, hoistSelf :: Boolean }

flattenModule :: PyModule -> PyModule
flattenModule mod = mod { decls = (flattenStmts 0 mod.decls).stmts }

flattenStmts :: Int -> Array PyStmt -> { stmts :: Array PyStmt, nextId :: Int }
flattenStmts nid0 =
  foldl
    ( \acc s ->
        let r = flattenStmt acc.nextId s in { stmts: acc.stmts <> r.stmts, nextId: r.nextId }
    )
    { stmts: [], nextId: nid0 }

flattenStmt :: Int -> PyStmt -> { stmts :: Array PyStmt, nextId :: Int }
flattenStmt nid = case _ of
  PyDef d ->
    { stmts: [ PyDef (d { body = (flattenStmts 0 d.body).stmts }) ], nextId: nid }
  PyAssign l r -> withTop nid r (\e -> PyAssign l e)
  PyReturn (Just e) -> withTop nid e (\e' -> PyReturn (Just e'))
  PyExprStmt e -> withTop nid e PyExprStmt
  PyRaise e -> withTop nid e PyRaise
  PyIf c t f ->
    let
      cRes = flattenTopExpr nid c
      tRes = flattenStmts cRes.nextId t
      fRes = flattenStmts tRes.nextId f
    in
      { stmts: cRes.stmts <> [ PyIf cRes.expr tRes.stmts fRes.stmts ], nextId: fRes.nextId }
  PyWhile c b -> flattenWhileStmt nid c b
  PyForRange v lo hi b -> flattenForRangeStmt nid v lo hi b
  PyForIn v iter b ->
    let
      iRes = flattenTopExpr nid iter
      bRes = flattenStmts iRes.nextId b
    in
      { stmts: iRes.stmts <> [ PyForIn v iRes.expr bRes.stmts ], nextId: bRes.nextId }
  other -> { stmts: [ other ], nextId: nid }

withTop :: Int -> PyExpr -> (PyExpr -> PyStmt) -> { stmts :: Array PyStmt, nextId :: Int }
withTop nid e mk =
  let
    r = flattenTopExpr nid e
  in
    { stmts: r.stmts <> [ mk r.expr ], nextId: r.nextId }

flattenWhileStmt :: Int -> PyExpr -> Array PyStmt -> { stmts :: Array PyStmt, nextId :: Int }
flattenWhileStmt nid c b
  | exprDepth c <= maxExprDepth =
      let
        bRes = flattenStmts nid b
      in
        { stmts: [ PyWhile c bRes.stmts ], nextId: bRes.nextId }
  | otherwise =
      let
        cRes = flattenExpr nid c
        bRes = flattenStmts cRes.nextId b
        guard = PyIf (PyUnary PyNot cRes.expr) [ PyBreak ] []
      in
        { stmts: [ PyWhile (PyBool true) (cRes.stmts <> [ guard ] <> bRes.stmts) ]
        , nextId: bRes.nextId
        }

flattenForRangeStmt
  :: Int -> PyIdent -> PyExpr -> PyExpr -> Array PyStmt -> { stmts :: Array PyStmt, nextId :: Int }
flattenForRangeStmt nid v lo hi b
  | exprDepth lo <= maxExprDepth && exprDepth hi <= maxExprDepth =
      let
        bRes = flattenStmts nid b
      in
        { stmts: [ PyForRange v lo hi bRes.stmts ], nextId: bRes.nextId }
  | otherwise =
      let
        r = flattenSeq nid [ lo, hi ]
        lo' = fromMaybe lo (Array.index r.exprs 0)
        hi' = fromMaybe hi (Array.index r.exprs 1)
        bRes = flattenStmts r.nextId b
      in
        { stmts: r.stmts <> [ PyForRange v lo' hi' bRes.stmts ], nextId: bRes.nextId }

flattenTopExpr :: Int -> PyExpr -> FlatRes
flattenTopExpr nid e =
  if exprDepth e <= maxExprDepth then { stmts: [], expr: e, nextId: nid }
  else flattenExpr nid e

flattenExpr :: Int -> PyExpr -> FlatRes
flattenExpr nid expr
  | exprDepth expr < hoistDepth = { stmts: [], expr, nextId: nid }
  | otherwise = case expr of
      PyList xs -> wrapSeq nid xs PyList
      PyTuple xs -> wrapSeq nid xs PyTuple
      PyDict pairs -> flattenDict nid Nothing pairs
      PyDictUpdate base pairs -> flattenDict nid (Just base) pairs
      PyAttr e field -> wrapChild nid e (\e' -> PyAttr e' field)
      PyIndex e ix -> flattenPair nid e ix PyIndex
      PyCall fn args -> flattenCall nid fn args
      PyRuntimeCall helper args -> wrapSeq nid args (PyRuntimeCall helper)
      PyUnary op e -> wrapChild nid e (PyUnary op)
      PyTypeIs e cls -> wrapChild nid e (\e' -> PyTypeIs e' cls)
      PyBinary op a b
        | op == PyAnd || op == PyOr -> flattenShortCircuit nid op a b
        | otherwise -> flattenPair nid a b (PyBinary op)
      PyTernary c t f -> flattenTernary nid c t f
      PyLambda params body -> flattenLambda nid params body
      other -> { stmts: [], expr: other, nextId: nid }

wrapSeq :: Int -> Array PyExpr -> (Array PyExpr -> PyExpr) -> FlatRes
wrapSeq nid xs mk =
  let
    r = flattenSeq nid xs
  in
    { stmts: r.stmts, expr: mk r.exprs, nextId: r.nextId }

wrapChild :: Int -> PyExpr -> (PyExpr -> PyExpr) -> FlatRes
wrapChild nid e mk =
  let
    r0 = flattenExpr nid e
    r = if exprDepth r0.expr >= hoistDepth then bindTemp r0.nextId r0.stmts r0.expr else r0
  in
    { stmts: r.stmts, expr: mk r.expr, nextId: r.nextId }

flattenPair :: Int -> PyExpr -> PyExpr -> (PyExpr -> PyExpr -> PyExpr) -> FlatRes
flattenPair nid a b mk =
  let
    r = flattenSeq nid [ a, b ]
  in
    { stmts: r.stmts
    , expr: mk (fromMaybe a (Array.index r.exprs 0)) (fromMaybe b (Array.index r.exprs 1))
    , nextId: r.nextId
    }

flattenCall :: Int -> PyExpr -> Array PyExpr -> FlatRes
flattenCall nid fn args =
  let
    r = flattenSeq nid (Array.cons fn args)
  in
    case Array.uncons r.exprs of
      Just { head, tail } -> { stmts: r.stmts, expr: PyCall head tail, nextId: r.nextId }
      Nothing -> { stmts: r.stmts, expr: PyCall fn args, nextId: r.nextId }

flattenDict :: Int -> Maybe PyExpr -> Array (Tuple String PyExpr) -> FlatRes
flattenDict nid mbBase pairs =
  let
    keys = map (\(Tuple k _) -> k) pairs
    vals = map (\(Tuple _ v) -> v) pairs
  in
    case mbBase of
      Nothing ->
        let
          r = flattenSeq nid vals
        in
          { stmts: r.stmts, expr: PyDict (Array.zip keys r.exprs), nextId: r.nextId }
      Just base ->
        let
          r = flattenSeq nid (Array.cons base vals)
        in
          case Array.uncons r.exprs of
            Just { head, tail } ->
              { stmts: r.stmts, expr: PyDictUpdate head (Array.zip keys tail), nextId: r.nextId }
            Nothing -> { stmts: r.stmts, expr: PyDictUpdate base pairs, nextId: r.nextId }

-- | Flatten a strict left-to-right sequence of sub-expressions. If any element
-- | emits hoisted statements or must be hoisted for depth, every preceding
-- | non-atomic sibling is also bound in order so side-effect ordering is exact.
flattenSeq :: Int -> Array PyExpr -> { stmts :: Array PyStmt, exprs :: Array PyExpr, nextId :: Int }
flattenSeq nid0 exprs =
  let
    walked = foldl walkStep { items: [], nextId: nid0 } exprs
    lastHoist =
      ( foldl
          ( \a it ->
              let
                needs = not (Array.null it.stmts) || it.hoistSelf
              in
                { i: a.i + 1, last: if needs then a.i else a.last }
          )
          { i: 0, last: -1 }
          walked.items
      ).last
  in
    if lastHoist < 0 then
      { stmts: [], exprs: map _.expr walked.items, nextId: walked.nextId }
    else
      emitSeqItems walked.nextId lastHoist walked.items
  where
  walkStep acc e =
    let
      r = flattenExpr acc.nextId e
      item = { stmts: r.stmts, expr: r.expr, hoistSelf: exprDepth r.expr >= hoistDepth }
    in
      { items: Array.snoc acc.items item, nextId: r.nextId }

emitSeqItems
  :: Int -> Int -> Array SeqItem -> { stmts :: Array PyStmt, exprs :: Array PyExpr, nextId :: Int }
emitSeqItems nid0 lastHoist items =
  let
    res = foldl step { idx: 0, stmts: [], exprs: [], nextId: nid0 } items
  in
    { stmts: res.stmts, exprs: res.exprs, nextId: res.nextId }
  where
  step acc item
    | item.hoistSelf || (acc.idx < lastHoist && not (isSimpleAtom item.expr)) =
        let
          b = bindTemp acc.nextId item.stmts item.expr
        in
          { idx: acc.idx + 1
          , stmts: acc.stmts <> b.stmts
          , exprs: Array.snoc acc.exprs b.expr
          , nextId: b.nextId
          }
    | otherwise =
        { idx: acc.idx + 1
        , stmts: acc.stmts <> item.stmts
        , exprs: Array.snoc acc.exprs item.expr
        , nextId: acc.nextId
        }

flattenShortCircuit :: Int -> PyBinaryOp -> PyExpr -> PyExpr -> FlatRes
flattenShortCircuit nid op a b =
  let
    terms = collectSpine op (PyBinary op a b)
    tmp = PyVar (Qualified Nothing (PyGenIdent ("_fl_" <> show nid)))
    cond = if op == PyAnd then tmp else PyUnary PyNot tmp
  in
    case Array.uncons terms of
      Nothing -> { stmts: [], expr: PyBinary op a b, nextId: nid }
      Just { head, tail } ->
        let
          hRes = flattenExpr (nid + 1) head
          initAcc = { stmts: hRes.stmts <> [ PyAssign tmp hRes.expr ], nextId: hRes.nextId }
          finalAcc = foldl (stepTerm cond tmp) initAcc tail
        in
          { stmts: finalAcc.stmts, expr: tmp, nextId: finalAcc.nextId }
  where
  stepTerm cond tmp acc term =
    let
      tRes = flattenExpr acc.nextId term
      branch = PyIf cond (tRes.stmts <> [ PyAssign tmp tRes.expr ]) []
    in
      { stmts: Array.snoc acc.stmts branch, nextId: tRes.nextId }

collectSpine :: PyBinaryOp -> PyExpr -> Array PyExpr
collectSpine op = go []
  where
  go acc = case _ of
    PyBinary op' a b | op' == op -> go (go acc a) b
    e -> Array.snoc acc e

flattenTernary :: Int -> PyExpr -> PyExpr -> PyExpr -> FlatRes
flattenTernary nid c t f =
  let
    tmp = PyVar (Qualified Nothing (PyGenIdent ("_fl_" <> show nid)))
    res = emitTernaryChain tmp (nid + 1) (PyTernary c t f)
  in
    { stmts: res.stmts, expr: tmp, nextId: res.nextId }

emitTernaryChain :: PyExpr -> Int -> PyExpr -> { stmts :: Array PyStmt, nextId :: Int }
emitTernaryChain tmp nid = case _ of
  PyTernary c t f ->
    let
      cRes = flattenExpr nid c
      tRes = flattenExpr cRes.nextId t
      fRes = emitTernaryChain tmp tRes.nextId f
      branch = PyIf cRes.expr (tRes.stmts <> [ PyAssign tmp tRes.expr ]) fRes.stmts
    in
      { stmts: cRes.stmts <> [ branch ], nextId: fRes.nextId }
  leaf ->
    let
      lRes = flattenExpr nid leaf
    in
      { stmts: lRes.stmts <> [ PyAssign tmp lRes.expr ], nextId: lRes.nextId }

flattenLambda :: Int -> Array PyIdent -> PyExpr -> FlatRes
flattenLambda nid params body =
  let
    fnId = PyGenIdent ("_fl_fn_" <> show nid)
    bRes = flattenExpr (nid + 1) body
    defStmt = PyDef { name: fnId, params, body: bRes.stmts <> [ PyReturn (Just bRes.expr) ] }
  in
    { stmts: [ defStmt ], expr: PyVar (Qualified Nothing fnId), nextId: bRes.nextId }

bindTemp :: Int -> Array PyStmt -> PyExpr -> FlatRes
bindTemp nid preStmts e =
  let
    tmp = PyVar (Qualified Nothing (PyGenIdent ("_fl_" <> show nid)))
  in
    { stmts: preStmts <> [ PyAssign tmp e ], expr: tmp, nextId: nid + 1 }

isSimpleAtom :: PyExpr -> Boolean
isSimpleAtom = case _ of
  PyVar _ -> true
  PyForeignVar _ -> true
  PyInt _ -> true
  PyFloat _ -> true
  PyStr _ -> true
  PyBool _ -> true
  PyNone -> true
  PyUnit -> true
  PyLambda _ body -> exprDepth body < hoistDepth
  _ -> false

isSimpleCallable :: PyExpr -> Boolean
isSimpleCallable = case _ of
  PyVar _ -> true
  PyForeignVar _ -> true
  PyAttr _ _ -> true
  PyRaw _ -> true
  _ -> false

exprDepth :: PyExpr -> Int
exprDepth = case _ of
  PyInt n -> if n < 0 then 1 else 0
  PyList xs -> 1 + maxExprsDepth xs
  PyTuple xs -> 1 + maxExprsDepth xs
  PyDict pairs -> 1 + maxPairsDepth pairs
  PyDictUpdate base pairs -> 1 + max (exprDepth base) (maxPairsDepth pairs)
  PyAttr e _ -> 1 + exprDepth e
  PyIndex e ix -> 1 + max (exprDepth e) (exprDepth ix)
  PyCall fn args -> max ((if isSimpleCallable fn then 0 else 1) + exprDepth fn)
    (1 + maxExprsDepth args)
  PyRuntimeCall _ args -> 1 + maxExprsDepth args
  PyLambda _ body -> 1 + exprDepth body
  PyUnary _ e -> 1 + exprDepth e
  PyBinary _ a b -> 1 + max (exprDepth a) (exprDepth b)
  PyTernary c t f -> 1 + max (exprDepth c) (max (exprDepth t) (exprDepth f))
  PyTypeIs e _ -> 2 + exprDepth e
  _ -> 0

maxExprsDepth :: Array PyExpr -> Int
maxExprsDepth = foldl (\acc e -> max acc (exprDepth e)) 0

maxPairsDepth :: Array (Tuple String PyExpr) -> Int
maxPairsDepth = foldl (\acc (Tuple _ e) -> max acc (exprDepth e)) 0
