-- | Pure integer-variable classification, copy-equivalence tracking, and
-- | boolean-flag condition provenance helpers for `Pypurs.PyPass.Int32Range`.
module Pypurs.PyPass.Int32Range.Facts
  ( CondMap
  , CopyMap
  , collectIntVarsStmts
  , dropCondsFor
  , dropCopyFor
  , extractIfCondFlag
  , isPureIntCond
  , lookupCopySource
  , recordAssignCond
  , recordCopy
  ) where

import Prelude

import Data.Array as Array
import Data.Foldable (all, any, foldl)
import Data.Map (Map)
import Data.Map as Map
import Data.Maybe (Maybe(..))
import Data.Set (Set)
import Data.Set as Set
import Data.Tuple (Tuple(..))
import Pypurs.PyAst
  ( PyBinaryOp(..)
  , PyExpr(..)
  , PyIdent
  , PyStmt(..)
  , PyUnaryOp(..)
  , identToString
  )
import Pypurs.PyPass.Int32Range.Guard (collectAssignedStmts)
import Pypurs.PyPass.Int32Range.Interval (isWrap32, unwrapWrap32)
import Pypurs.RuntimeNames as RN
import PureScript.Backend.Optimizer.CoreFn (Qualified(..))

type CondMap = Map String (Array PyExpr)
type CopyMap = Map String String

lookupCopySource :: CopyMap -> String -> Maybe String
lookupCopySource copies k = Map.lookup k copies

recordCopy :: CopyMap -> String -> String -> CopyMap
recordCopy copies dst src
  | dst == src = dropCopyFor copies (Set.singleton dst)
  | otherwise =
      let
        cleaned = dropCopyFor copies (Set.singleton dst)
        root = case Map.lookup src cleaned of
          Just r | r /= dst -> r
          _ -> src
      in
        Map.insert dst root cleaned

dropCopyFor :: CopyMap -> Set String -> CopyMap
dropCopyFor copies mut =
  Map.filterWithKey (\k v -> not (Set.member k mut) && not (Set.member v mut)) copies

dropCondsFor :: CondMap -> Set String -> CondMap
dropCondsFor cm mut =
  Map.filterWithKey
    (\k cs -> not (Set.member k mut) && not (any (exprMentionsAny mut) cs))
    cm

recordAssignCond :: CondMap -> String -> PyExpr -> CondMap
recordAssignCond cm flag rhs =
  let
    cleaned = dropCondsFor cm (Set.singleton flag)
  in
    if isPureIntCond rhs && not (exprMentionsAny (Set.singleton flag) rhs) then
      Map.insert flag [ rhs ] cleaned
    else cleaned

data FlagBranch
  = FlagAlwaysFalse String
  | FlagConds String (Array PyExpr)
  | FlagUnknown

extractIfCondFlag :: PyExpr -> Array PyStmt -> Array PyStmt -> Maybe (Tuple String (Array PyExpr))
extractIfCondFlag c t f = case analyzeBranch [ PyIf c t f ] of
  FlagConds flag cs | not (Array.null cs) -> Just (Tuple flag cs)
  _ -> Nothing

analyzeBranch :: Array PyStmt -> FlagBranch
analyzeBranch stmts = case Array.unsnoc stmts of
  Nothing -> FlagUnknown
  Just { init: prefix, last } ->
    case collectCopyPrefix prefix of
      Nothing -> FlagUnknown
      Just subst ->
        let
          tailMut = collectAssignedStmts Set.empty [ last ]
          prefAssigned = Map.keys subst
          inner = analyzeLastStmt last
        in
          case inner of
            FlagAlwaysFalse flag -> FlagAlwaysFalse flag
            FlagConds flag cs ->
              let
                cs' = map (substCondVars subst) cs
                ok = not (any (exprMentionsAny tailMut) cs')
                  && not (any (exprMentionsAny prefAssigned) cs')
              in
                if ok then FlagConds flag cs' else FlagConds flag []
            FlagUnknown -> FlagUnknown

analyzeLastStmt :: PyStmt -> FlagBranch
analyzeLastStmt = case _ of
  PyAssign (PyVar (Qualified Nothing id_)) (PyBool false) ->
    FlagAlwaysFalse (identToString id_)
  PyAssign (PyVar (Qualified Nothing id_)) rhs ->
    let
      k = identToString id_
    in
      if isPureIntCond rhs && not (exprMentionsAny (Set.singleton k) rhs) then FlagConds k [ rhs ]
      else FlagConds k []
  PyIf c t f ->
    let
      mutT = collectAssignedStmts Set.empty t
      mutF = collectAssignedStmts Set.empty f
      posC = if isPureIntCond c then [ c ] else []
      negC = if isPureIntCond c then [ PyUnary PyNot c ] else []
    in
      case analyzeBranch t, analyzeBranch f of
        FlagConds flag tCs, FlagAlwaysFalse flagF
          | flag == flagF && not (any (exprMentionsAny mutT) posC) ->
              FlagConds flag (posC <> tCs)
        FlagAlwaysFalse flagT, FlagConds flag fCs
          | flag == flagT && not (any (exprMentionsAny mutF) negC) ->
              FlagConds flag (negC <> fCs)
        _, _ -> FlagUnknown
  _ -> FlagUnknown

collectCopyPrefix :: Array PyStmt -> Maybe (Map String PyIdent)
collectCopyPrefix = foldl step (Just Map.empty)
  where
  step acc stmt = do
    m <- acc
    case stmt of
      PyAssign (PyVar (Qualified Nothing dst)) (PyVar (Qualified Nothing src)) ->
        let
          d = identToString dst
          s = identToString src
          resolved = case Map.lookup s m of
            Just r -> r
            Nothing -> src
        in
          if d == identToString resolved || all (\v -> identToString v /= d) m then
            Just (Map.insert d resolved m)
          else Nothing
      _ -> Nothing

substCondVars :: Map String PyIdent -> PyExpr -> PyExpr
substCondVars subst = go
  where
  go = case _ of
    PyVar (Qualified Nothing id_) -> case Map.lookup (identToString id_) subst of
      Just repl -> PyVar (Qualified Nothing repl)
      Nothing -> PyVar (Qualified Nothing id_)
    PyUnary op e -> PyUnary op (go e)
    PyBinary op a b -> PyBinary op (go a) (go b)
    other -> other

isPureIntCond :: PyExpr -> Boolean
isPureIntCond = case _ of
  PyBinary PyAnd a b -> isPureIntCond a && isPureIntCond b
  PyBinary PyOr a b -> isPureIntCond a && isPureIntCond b
  PyUnary PyNot a -> isPureIntCond a
  PyBinary op a b | isOrdOp op -> isPureIntVal a && isPureIntVal b
  _ -> false

isOrdOp :: PyBinaryOp -> Boolean
isOrdOp = case _ of
  PyLt -> true
  PyLte -> true
  PyGt -> true
  PyGte -> true
  PyEq -> true
  PyNeq -> true
  _ -> false

isPureIntVal :: PyExpr -> Boolean
isPureIntVal = case _ of
  PyInt _ -> true
  PyVar (Qualified Nothing _) -> true
  _ -> false

exprMentionsAny :: Set String -> PyExpr -> Boolean
exprMentionsAny vars = go
  where
  go = case _ of
    PyVar (Qualified Nothing id_) -> Set.member (identToString id_) vars
    PyUnary _ e -> go e
    PyBinary _ a b -> go a || go b
    _ -> false

-- | Collect variables guaranteed to hold pure Python `int` values (never float,
-- | bool, str, container, or callable) via bounded fixed-point propagation.
collectIntVarsStmts :: Set String -> Array PyStmt -> Set String
collectIntVarsStmts acc0 stmts =
  let
    nonInt = collectNonIntStmts Set.empty stmts
    s0 = Set.difference (collectBaseIntStmts acc0 stmts) nonInt
    s1 = Set.difference (expandIntStmts s0 stmts) nonInt
    s2 = Set.difference (expandIntStmts s1 stmts) nonInt
  in
    Set.difference (expandIntStmts s2 stmts) nonInt

collectNonIntStmts :: Set String -> Array PyStmt -> Set String
collectNonIntStmts acc stmts = foldl collectNonIntStmt acc stmts

collectNonIntStmt :: Set String -> PyStmt -> Set String
collectNonIntStmt acc = case _ of
  PyAssign (PyVar (Qualified Nothing id_)) rhs | isNonIntExpr rhs ->
    Set.insert (identToString id_) acc
  PyIf _ t f -> collectNonIntStmts (collectNonIntStmts acc t) f
  PyWhile _ b -> collectNonIntStmts acc b
  PyForRange _ _ _ b -> collectNonIntStmts acc b
  PyForIn _ _ b -> collectNonIntStmts acc b
  _ -> acc

isNonIntExpr :: PyExpr -> Boolean
isNonIntExpr = case _ of
  PyFloat _ -> true
  PyStr _ -> true
  PyBool _ -> true
  PyNone -> true
  PyUnit -> true
  PyList _ -> true
  PyTuple _ -> true
  PyDict _ -> true
  PyDictUpdate _ _ -> true
  PyLambda _ _ -> true
  PyUnary PyNot _ -> true
  PyBinary op _ _ -> isBoolOrFloatOp op
  PyRuntimeCall h _ ->
    h == RN.numDivHelper || h == RN.numModHelper || h == RN.numPowHelper || h == RN.refClass
  _ -> false

isBoolOrFloatOp :: PyBinaryOp -> Boolean
isBoolOrFloatOp = case _ of
  PyDiv -> true
  PyEq -> true
  PyNeq -> true
  PyLt -> true
  PyLte -> true
  PyGt -> true
  PyGte -> true
  PyAnd -> true
  PyOr -> true
  PyIs -> true
  PyIsNot -> true
  PyIn -> true
  PyNotIn -> true
  _ -> false

collectBaseIntStmts :: Set String -> Array PyStmt -> Set String
collectBaseIntStmts acc stmts = foldl collectBaseIntStmt acc stmts

collectBaseIntStmt :: Set String -> PyStmt -> Set String
collectBaseIntStmt acc = case _ of
  PyAssign (PyVar (Qualified Nothing id_)) rhs | isBaseIntRhs rhs ->
    collectIntVarsExpr (Set.insert (identToString id_) acc) rhs
  PyAssign _ rhs -> collectIntVarsExpr acc rhs
  PyReturn (Just e) -> collectIntVarsExpr acc e
  PyExprStmt e -> collectIntVarsExpr acc e
  PyIf c t f -> collectBaseIntStmts (collectBaseIntStmts (collectIntVarsExpr acc c) t) f
  PyWhile c b -> collectBaseIntStmts (collectIntVarsExpr acc c) b
  PyForRange v lo hi b ->
    collectBaseIntStmts
      (collectIntVarsExpr (collectIntVarsExpr (Set.insert (identToString v) acc) lo) hi)
      b
  PyForIn _ it b -> collectBaseIntStmts (collectIntVarsExpr acc it) b
  _ -> acc

isBaseIntRhs :: PyExpr -> Boolean
isBaseIntRhs = case _ of
  PyInt _ -> true
  PyCall (PyRaw "len") [ _ ] -> true
  PyCall (PyRaw "ord") [ _ ] -> true
  PyBinary PyBitAnd _ (PyInt m) | m >= 0 -> true
  PyBinary PyBitAnd (PyInt m) _ | m >= 0 -> true
  PyBinary PyMod _ (PyInt m) | m > 0 -> true
  PyBinary PyShr _ (PyInt s) | s >= 0 && s <= 31 -> true
  e -> isWrap32 e

expandIntStmts :: Set String -> Array PyStmt -> Set String
expandIntStmts acc stmts = foldl expandIntStmt acc stmts

expandIntStmt :: Set String -> PyStmt -> Set String
expandIntStmt acc = case _ of
  PyAssign (PyVar (Qualified Nothing id_)) rhs | isKnownIntExpr acc rhs ->
    Set.insert (identToString id_) acc
  PyIf _ t f -> expandIntStmts (expandIntStmts acc t) f
  PyWhile _ b -> expandIntStmts acc b
  PyForRange _ _ _ b -> expandIntStmts acc b
  PyForIn _ _ b -> expandIntStmts acc b
  _ -> acc

isKnownIntExpr :: Set String -> PyExpr -> Boolean
isKnownIntExpr iv = case _ of
  PyVar (Qualified Nothing id_) -> Set.member (identToString id_) iv
  PyTernary _ t f -> isKnownIntExpr iv t && isKnownIntExpr iv f
  PyBinary op a b | op == PyAdd || op == PySub || op == PyMul || op == PyFloorDiv ->
    isKnownIntExpr iv a && isKnownIntExpr iv b
  PyUnary PyNeg a -> isKnownIntExpr iv a
  PyUnary PyBitNot a -> isKnownIntExpr iv a
  e -> isBaseIntRhs e

collectIntVarsExpr :: Set String -> PyExpr -> Set String
collectIntVarsExpr acc expr = case unwrapWrap32 expr of
  Just inner -> collectIntOperands acc inner
  Nothing -> case expr of
    PyList xs -> foldl collectIntVarsExpr acc xs
    PyTuple xs -> foldl collectIntVarsExpr acc xs
    PyDict ps -> foldl (\a (Tuple _ e) -> collectIntVarsExpr a e) acc ps
    PyDictUpdate b ps ->
      foldl (\a (Tuple _ e) -> collectIntVarsExpr a e) (collectIntVarsExpr acc b) ps
    PyAttr e _ -> collectIntVarsExpr acc e
    PyIndex a i -> collectIntVarsExpr (collectIntVarsExpr acc a) i
    PyCall f xs -> foldl collectIntVarsExpr (collectIntVarsExpr acc f) xs
    PyRuntimeCall _ xs -> foldl collectIntVarsExpr acc xs
    PyUnary _ e -> collectIntVarsExpr acc e
    PyBinary _ a b -> collectIntVarsExpr (collectIntVarsExpr acc a) b
    PyTernary c t f -> collectIntVarsExpr (collectIntVarsExpr (collectIntVarsExpr acc c) t) f
    _ -> acc

collectIntOperands :: Set String -> PyExpr -> Set String
collectIntOperands acc = case _ of
  PyVar (Qualified Nothing id_) -> Set.insert (identToString id_) acc
  PyBinary op a b | op == PyAdd || op == PySub || op == PyMul || op == PyFloorDiv || op == PyMod ->
    collectIntOperands (collectIntOperands acc a) b
  PyCall (PyRaw "int")
    [ PyBinary PyMul (PyCall (PyRaw "float") [ a ]) (PyCall (PyRaw "float") [ b ]) ] ->
    collectIntOperands (collectIntOperands acc a) b
  PyUnary PyNeg a -> collectIntOperands acc a
  other -> collectIntVarsExpr acc other
