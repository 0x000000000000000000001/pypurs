-- | Single and mutual tail-call optimization (TCO) lowering to Python `while True:` loops.
module Pypurs.CodeGen.Convert.Tco
  ( toTcoBinding
  , toTcoBindings
  , isTcoJoin
  , toTcoJoin
  , hasInnerTcoJoin
  , codegenTcoMutualLoop
  , codegenTcoJump
  ) where

import Prelude

import Control.Alternative (guard)
import Data.Array as Array
import Data.Array.NonEmpty (NonEmptyArray)
import Data.Array.NonEmpty as NonEmptyArray
import Data.Foldable (any)
import Data.Maybe (Maybe(..))
import Data.Traversable (traverse)
import Data.Tuple (Tuple(..), uncurry)
import Pypurs.CodeGen.Convert.Env
  ( BlockMode
  , CodegenEnv
  , CodegenRefType(..)
  , TcoBinding
  , TcoJoin
  , asUncurriedIdent
  , freshNames
  , localVar
  )
import Pypurs.PyAst (PyBinaryOp(..), PyExpr(..), PyIdent(..), PyStmt(..))
import Pypurs.PyAst.Names (escapeIdent)
import PureScript.Backend.Optimizer.Codegen.Tco
  ( TcoAnalysis(..)
  , TcoExpr(..)
  , TcoPop
  , TcoRef
  , TcoRole
  , TcoScope
  )
import PureScript.Backend.Optimizer.Codegen.Tco as Tco
import PureScript.Backend.Optimizer.CoreFn (Ident)
import PureScript.Backend.Optimizer.Syntax (BackendSyntax(..))

toTcoBinding :: Ident -> TcoExpr -> Maybe TcoBinding
toTcoBinding name = case _ of
  TcoExpr _ (Typed _ inner) -> toTcoBinding name inner
  TcoExpr _ (Abs arguments body) -> Just { arguments, body, name }
  _ -> Nothing

toTcoBindings :: TcoRole -> NonEmptyArray (Tuple Ident TcoExpr) -> Maybe (NonEmptyArray TcoBinding)
toTcoBindings role bindings = do
  guard role.isLoop
  traverse (uncurry toTcoBinding) bindings

isTcoJoin :: TcoScope -> TcoRole -> Boolean
isTcoJoin tcoScope role = Array.any (flip Tco.inTcoScope tcoScope) role.joins

toTcoJoin :: TcoScope -> TcoRole -> TcoExpr -> Maybe TcoJoin
toTcoJoin tcoScope role = case _ of
  TcoExpr _ (Typed _ inner) -> toTcoJoin tcoScope role inner
  TcoExpr _ (Abs args body) | isTcoJoin tcoScope role ->
    Just { curried: true, arguments: NonEmptyArray.toArray args, body }
  TcoExpr _ (UncurriedAbs args body) | isTcoJoin tcoScope role ->
    Just { curried: false, arguments: args, body }
  _ -> Nothing

hasInnerTcoJoin :: NonEmptyArray TcoRef -> TcoExpr -> Boolean
hasInnerTcoJoin targetRefs = go
  where
  go (TcoExpr (TcoAnalysis { role }) expr) =
    let
      joinsHere = case expr of
        Let _ _ _ _ -> Array.any (\r -> NonEmptyArray.elem r targetRefs) role.joins
        LetRec _ _ _ -> Array.any (\r -> NonEmptyArray.elem r targetRefs) role.joins
        _ -> false
    in
      joinsHere || any go expr

-- | Emit single or mutual TCO loop functions + curried entrypoints.
codegenTcoMutualLoop
  :: (BlockMode -> CodegenEnv -> TcoExpr -> Array PyStmt)
  -> Boolean
  -> BlockMode
  -> CodegenEnv
  -> Ident
  -> NonEmptyArray (Tuple Ident TcoBinding)
  -> Array PyStmt
codegenTcoMutualLoop emitBlock isTopLevel mode env tcoIdent bindings =
  case NonEmptyArray.toArray bindings of
    [ Tuple fnIdent b ] ->
      codegenSingleTco emitBlock isTopLevel mode env tcoIdent fnIdent b
    arr ->
      codegenMultiTco emitBlock isTopLevel mode env tcoIdent arr

codegenSingleTco
  :: (BlockMode -> CodegenEnv -> TcoExpr -> Array PyStmt)
  -> Boolean
  -> BlockMode
  -> CodegenEnv
  -> Ident
  -> Ident
  -> TcoBinding
  -> Array PyStmt
codegenSingleTco emitBlock isTopLevel mode env tcoIdent fnIdent b =
  let
    arity = NonEmptyArray.length b.arguments
    { value: paramIds, accum: envBody } = freshNames RefStrict env b.arguments
    paramPyIds = map PyUserIdent (NonEmptyArray.toArray paramIds)
    argVars = Array.mapWithIndex (\i _ -> tcoArgIdent tcoIdent i) paramPyIds
    initAssigns = Array.zipWith (\v p -> PyAssign (localVar v) (localVar p)) argVars paramPyIds
    bindLocals = Array.zipWith (\p v -> PyAssign (localVar p) (localVar v)) paramPyIds argVars
    bodyStmts = emitBlock mode envBody b.body
    loopStmt = PyWhile (PyBool true) (bindLocals <> bodyStmts)
    fullBody = initAssigns <> [ loopStmt ]
  in
    if arity == 1 then
      [ PyDef { name: PyUserIdent fnIdent, params: paramPyIds, body: fullBody } ]
    else
      let
        workerId = asUncurriedIdent fnIdent
        workerDef = PyDef { name: workerId, params: paramPyIds, body: fullBody }
        curriedDef = mkCurriedDef fnIdent workerId arity
      in
        if isTopLevel then [ workerDef, curriedDef ]
        else [ workerDef, curriedDef ]

codegenMultiTco
  :: (BlockMode -> CodegenEnv -> TcoExpr -> Array PyStmt)
  -> Boolean
  -> BlockMode
  -> CodegenEnv
  -> Ident
  -> Array (Tuple Ident TcoBinding)
  -> Array PyStmt
codegenMultiTco emitBlock _isTopLevel mode env tcoIdent arr =
  let
    tagVar = tcoTagIdent tcoIdent
    maxArgs = Array.foldl (\m (Tuple _ b) -> max m (NonEmptyArray.length b.arguments)) 0 arr
    slotVars =
      if maxArgs <= 0 then []
      else map (tcoArgIdent tcoIdent) (Array.range 0 (maxArgs - 1))
    dispatchParams = [ tagVar ] <> slotVars
    dispatchBranches = Array.mapWithIndex (mkBranch tagVar) arr
    dispatchBody = [ PyWhile (PyBool true) [ chainIfs dispatchBranches ] ]
    dispatchDef = PyDef { name: PyUserIdent tcoIdent, params: dispatchParams, body: dispatchBody }
    wrappers = Array.concat (Array.mapWithIndex (mkWrapper maxArgs) arr)
  in
    [ dispatchDef ] <> wrappers
  where
  mkBranch tagVar idx (Tuple _ b) =
    let
      { value: paramIds, accum: envBody } = freshNames RefStrict env b.arguments
      paramPyIds = map PyUserIdent (NonEmptyArray.toArray paramIds)
      binds = Array.mapWithIndex
        (\i p -> PyAssign (localVar p) (localVar (tcoArgIdent tcoIdent i)))
        paramPyIds
      cond = PyBinary PyEq (localVar tagVar) (PyInt idx)
    in
      Tuple cond (binds <> emitBlock mode envBody b.body)

  mkWrapper maxArgs idx (Tuple fnIdent b) =
    let
      arity = NonEmptyArray.length b.arguments
      params = map (\i -> PyGenIdent ("_p" <> show i)) (Array.range 0 (arity - 1))
      padCount = maxArgs - arity
      callArgs =
        [ PyInt idx ] <> map localVar params <> Array.replicate padCount PyNone
      callDispatch = PyCall (localVar (PyUserIdent tcoIdent)) callArgs
    in
      if arity == 1 then
        [ PyDef { name: PyUserIdent fnIdent, params, body: [ PyReturn (Just callDispatch) ] } ]
      else
        let
          workerId = asUncurriedIdent fnIdent
          workerDef = PyDef { name: workerId, params, body: [ PyReturn (Just callDispatch) ] }
        in
          [ workerDef, mkCurriedDef fnIdent workerId arity ]

-- | Emit tail-call jump statements (assign next loop state and `continue`).
codegenTcoJump :: TcoPop -> Array PyExpr -> Array PyStmt
codegenTcoJump pop args =
  let
    isMulti = NonEmptyArray.length pop.group > 1
    assignTargets = Array.mapWithIndex (\i _ -> tcoArgIdent pop.ident i) args
    -- Evaluate all next args into a simultaneous tuple assignment when > 1 arg
    -- so `a, b = b, a + b` never clobbers an earlier argument before reading it.
    argStmts =
      if Array.length args == 0 then []
      else if Array.length args == 1 then
        case Array.head assignTargets, Array.head args of
          Just t, Just e -> [ PyAssign (localVar t) e ]
          _, _ -> []
      else
        [ PyAssign (PyTuple (map localVar assignTargets)) (PyTuple args) ]
    tagStmts =
      if isMulti then [ PyAssign (localVar (tcoTagIdent pop.ident)) (PyInt pop.index) ]
      else []
  in
    tagStmts <> argStmts <> [ PyContinue ]

tcoArgIdent :: Ident -> Int -> PyIdent
tcoArgIdent base ix = PyGenIdent ("_tco_a_" <> escapeIdent base <> "_" <> show ix)

tcoTagIdent :: Ident -> PyIdent
tcoTagIdent base = PyGenIdent ("_tco_tag_" <> escapeIdent base)

chainIfs :: Array (Tuple PyExpr (Array PyStmt)) -> PyStmt
chainIfs branches =
  Array.foldr (\(Tuple cond body) acc -> PyIf cond body [ acc ]) PyBreak branches

mkCurriedDef :: Ident -> PyIdent -> Int -> PyStmt
mkCurriedDef fnIdent workerId arity =
  let
    params = map (\i -> PyGenIdent ("_c" <> show i)) (Array.range 0 (arity - 1))
    callWorker = PyCall (localVar workerId) (map localVar params)
    curried = Array.foldr (\p acc -> PyLambda [ p ] acc) callWorker params
  in
    PyAssign (localVar (PyUserIdent fnIdent)) curried
