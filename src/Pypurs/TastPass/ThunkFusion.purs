-- | Fuse an immediately forced, closed thunk chain into a scalar TCO worker
-- | across `Int`, `Number` (strict per-step IEEE-754 order, no reassociation),
-- | `String`, and `Boolean`. Falls back to the original thunk builder for
-- | negative dynamic depths.
module Pypurs.TastPass.ThunkFusion (optimize, workerBudget) where

import Prelude

import Control.Monad.State (State, get, modify_, runState)
import Data.Array as A
import Data.Array.NonEmpty as NEA
import Data.Map (Map)
import Data.Map as Map
import Data.Maybe (Maybe(..))
import Data.Set (Set)
import Data.Set as Set
import Data.Traversable (traverse)
import Data.Tuple (Tuple(..))
import Pypurs.Budget as Budget
import Pypurs.TastPass.Common.Names (freshPrefixFor)
import Pypurs.TastPass.Common.NeutralExpr
  ( Binder
  , bounded
  , collectFlatApps
  , exprTypeOf
  , hasType
  , int
  , integer
  , local
  , peel
  , require
  , typed
  , valueInput
  )
import Pypurs.TastPass.Common.ScalarWorker (call, makeTypedWorkerWithBody)
import Pypurs.TastPass.Common.Scope (descendLocals)
import Pypurs.TastPass.Protocol (Result, privateName, smallModule, unchanged)
import PureScript.Backend.Optimizer.Convert (BackendBindingGroup, BackendModule)
import PureScript.Backend.Optimizer.CoreFn
  ( ExprType(..)
  , Ident(..)
  , Literal(..)
  , ModuleName(..)
  , Qualified(..)
  )
import PureScript.Backend.Optimizer.Semantics (NeutralExpr(..))
import PureScript.Backend.Optimizer.Syntax
  ( BackendOperator(..)
  , BackendOperator1(..)
  , BackendOperator2(..)
  , BackendOperatorNum(..)
  , BackendOperatorOrd(..)
  , BackendSyntax(..)
  , Level(..)
  , Pair(..)
  )

nodeBudget :: Int
nodeBudget = Budget.proofNodes

workerBudget :: Int
workerBudget = Budget.workerLimit

type ThunkPlan = { valType :: ExprType, stepBody :: NeutralExpr }

thunkTypeOf :: ExprType -> ExprType
thunkTypeOf valTy = Func [ Unit ] valTy

isScalarValType :: ExprType -> Boolean
isScalarValType = case _ of
  Int -> true
  Number -> true
  String -> true
  Boolean -> true
  _ -> false

extractThunkValType :: NeutralExpr -> Maybe ExprType
extractThunkValType expr = case exprTypeOf expr of
  Just (Func [ Int, Func [ Unit ] t, Unit ] t')
    | t == t' && isScalarValType t -> Just t
  Just (Func [ Int, Func [ Unit ] t ] (Func [ Unit ] t'))
    | t == t' && isScalarValType t -> Just t
  _ -> Nothing

paramsAndBody :: NeutralExpr -> { params :: Array Level, body :: NeutralExpr }
paramsAndBody expr = case peel expr of
  Abs args body ->
    let
      rest = paramsAndBody body
    in
      rest { params = map (\(Tuple _ level) -> level) (NEA.toArray args) <> rest.params }
  _ -> { params: [], body: expr }

pureUnit :: NeutralExpr -> Boolean
pureUnit expr = case peel expr of
  PrimUndefined -> true
  Var (Qualified (Just (ModuleName "Data.Unit")) (Ident "unit")) -> hasType Unit expr
  _ -> false

isCall :: Qualified Ident -> NeutralExpr -> Maybe (Array NeutralExpr)
isCall name expr = case peel expr of
  App fn args -> case peel fn of
    Var actual | actual == name -> Just (NEA.toArray args)
    _ -> Nothing
  _ -> Nothing

isForcedAcc :: Level -> NeutralExpr -> Boolean
isForcedAcc acc expr = case peel expr of
  App callee inputs -> local acc callee && NEA.length inputs == 1 && pureUnit (NEA.head inputs)
  _ -> false

rewriteThunkStep :: ExprType -> Level -> NeutralExpr -> Maybe { expr :: NeutralExpr, forced :: Int }
rewriteThunkStep valTy acc = go
  where
  valueRef = typed valTy (NeutralExpr (Local (Just (Ident "value")) (Level 1)))
  go e
    | isForcedAcc acc e = Just { expr: valueRef, forced: 1 }
    | otherwise = case peel e of
        Lit lit | litMatchesType valTy lit ->
          Just { expr: typed valTy (NeutralExpr (Lit lit)), forced: 0 }
        PrimOp (Op1 op a) | isAllowedOp1 valTy op -> do
          ra <- go a
          pure { expr: typed valTy (NeutralExpr (PrimOp (Op1 op ra.expr))), forced: ra.forced }
        PrimOp (Op2 op a b) | isAllowedOp2 valTy op -> do
          ra <- go a
          rb <- go b
          -- Preserve exact short-circuit semantics for Boolean &&/||: forbid forcing
          -- `acc unit` on the conditionally skipped right-hand side.
          require (not ((op == OpBooleanAnd || op == OpBooleanOr) && rb.forced > 0))
          pure
            { expr: typed valTy (NeutralExpr (PrimOp (Op2 op ra.expr rb.expr)))
            , forced: ra.forced + rb.forced
            }
        _ -> Nothing

litMatchesType :: forall a. ExprType -> Literal a -> Boolean
litMatchesType valTy = case _ of
  LitInt _ -> valTy == Int
  LitNumber _ -> valTy == Number
  LitString _ -> valTy == String
  LitBoolean _ -> valTy == Boolean
  _ -> false

isAllowedOp1 :: ExprType -> BackendOperator1 -> Boolean
isAllowedOp1 valTy = case _ of
  OpIntNegate -> valTy == Int
  OpIntBitNot -> valTy == Int
  OpNumberNegate -> valTy == Number
  OpBooleanNot -> valTy == Boolean
  _ -> false

isAllowedOp2 :: ExprType -> BackendOperator2 -> Boolean
isAllowedOp2 valTy = case _ of
  OpIntNum op -> valTy == Int && (op == OpAdd || op == OpSubtract || op == OpMultiply)
  OpIntBitAnd -> valTy == Int
  OpIntBitOr -> valTy == Int
  OpIntBitXor -> valTy == Int
  OpNumberNum op ->
    valTy == Number && (op == OpAdd || op == OpSubtract || op == OpMultiply || op == OpDivide)
  OpStringAppend -> valTy == String
  OpBooleanAnd -> valTy == Boolean
  OpBooleanOr -> valTy == Boolean
  _ -> false

proveBuilder :: Qualified Ident -> NeutralExpr -> Maybe ThunkPlan
proveBuilder name expr = do
  require (bounded nodeBudget expr)
  valTy <- extractThunkValType expr
  let thunkTy = thunkTypeOf valTy
  let fn = paramsAndBody expr
  case fn.params, peel fn.body of
    [ depth, acc ], Branch branches fallback -> do
      require (depth /= acc && NEA.length branches == 1 && hasType thunkTy fn.body)
      let Pair condition base = NEA.head branches
      case peel condition of
        PrimOp (Op2 (OpIntOrd OpEq) left right) ->
          require (local depth left && integer right == Just 0)
        _ -> Nothing
      require (local acc base)
      args <- isCall name fallback
      case args of
        [ nextDepth, nextAcc ] -> do
          case peel nextDepth of
            PrimOp (Op2 (OpIntNum OpSubtract) left right) ->
              require (local depth left && integer right == Just 1)
            _ -> Nothing
          require (hasType thunkTy nextAcc)
          let thunk = paramsAndBody nextAcc
          require
            ( A.length thunk.params == 1 && not (A.elem depth thunk.params) && not
                (A.elem acc thunk.params)
            )
          require (hasType valTy thunk.body)
          step <- rewriteThunkStep valTy acc thunk.body
          require (step.forced == 1)
          pure { valType: valTy, stepBody: step.expr }
        _ -> Nothing
    _, _ -> Nothing

type Locals = Set Binder

seedValue :: ExprType -> Locals -> NeutralExpr -> Maybe NeutralExpr
seedValue valTy available expr = do
  require (hasType (thunkTypeOf valTy) expr)
  let fn = paramsAndBody expr
  require (A.length fn.params == 1 && valueInput valTy available fn.body)
  case peel fn.body of
    Local _ level -> fn.body <$ require (not (A.elem level fn.params))
    _ -> Just fn.body

makeGuard :: ExprType -> Qualified Ident -> Qualified Ident -> NeutralExpr
makeGuard valTy builder worker = typed (Func [ Int, valTy ] valTy) $ NeutralExpr $ Abs
  (NEA.cons' (Tuple (Just (Ident "depth")) (Level 0)) [ Tuple (Just (Ident "seed")) (Level 1) ])
  body
  where
  thunkTy = thunkTypeOf valTy
  body = typed valTy $ NeutralExpr $ Branch
    (NEA.singleton (Pair nonNegative (typed valTy (call worker depth seed))))
    ( typed valTy
        (NeutralExpr (App (typed thunkTy (call builder depth initial)) (NEA.singleton unitInput)))
    )
  depth = typed Int (NeutralExpr (Local (Just (Ident "depth")) (Level 0)))
  seed = typed valTy (NeutralExpr (Local (Just (Ident "seed")) (Level 1)))
  nonNegative = typed Boolean (NeutralExpr (PrimOp (Op2 (OpIntOrd OpGte) depth (int 0))))
  initial = typed thunkTy (NeutralExpr (Abs (NEA.singleton (Tuple Nothing (Level 2))) seed))
  unitInput = typed Unit (NeutralExpr PrimUndefined)

type ScanState = { fuel :: Int, workers :: Set Ident, guards :: Set Ident }

type Candidate =
  { ident :: Ident
  , valType :: ExprType
  , count :: NeutralExpr
  , seed :: NeutralExpr
  , dynamic :: Boolean
  }

matchCandidate
  :: ModuleName -> Map Ident ThunkPlan -> Locals -> BackendSyntax NeutralExpr -> Maybe Candidate
matchCandidate moduleName builders available = case _ of
  App fn args ->
    let
      Tuple head flatArgs = collectFlatApps (NeutralExpr (App fn args))
    in
      case peel head, flatArgs of
        Var (Qualified (Just mn) ident), [ count, initial, input ] | mn == moduleName -> do
          plan <- Map.lookup ident builders
          require (hasType Int count && pureUnit input)
          dynamic <- case integer count of
            Just depth -> false <$ require (depth >= 0)
            Nothing -> case peel count of
              Local _ _ -> Just true
              _ -> Nothing
          seed <- seedValue plan.valType available initial
          pure { ident, valType: plan.valType, count, seed, dynamic }
        _, _ -> Nothing
  _ -> Nothing

scan
  :: ModuleName
  -> String
  -> String
  -> Map Ident ThunkPlan
  -> Locals
  -> NeutralExpr
  -> State ScanState NeutralExpr
scan moduleName prefix guardPrefix builders available expr@(NeutralExpr syntax) = do
  state <- get
  if state.fuel <= 0 then pure expr
  else do
    modify_ (\s -> s { fuel = s.fuel - 1 })
    case matchCandidate moduleName builders available syntax of
      Just { ident, valType, count, seed, dynamic }
        | Set.member ident state.workers || Set.size state.workers < workerBudget -> do
            modify_
              ( \s -> s
                  { workers = Set.insert ident s.workers
                  , guards = if dynamic then Set.insert ident s.guards else s.guards
                  }
              )
            let selectedPrefix = if dynamic then guardPrefix else prefix
            pure
              ( typed valType
                  ( call (Qualified (Just moduleName) (privateName selectedPrefix ident))
                      count
                      seed
                  )
              )
      _ -> descendLocals (scan moduleName prefix guardPrefix builders) available syntax

optimize :: BackendModule -> Result
optimize mod
  | not (smallModule mod) = unchanged mod
  | otherwise =
      let
        builders = Map.fromFoldable
          ( A.mapMaybe
              ( \g -> case g.recursive, g.bindings of
                  true, [ Tuple ident expr ] -> Tuple ident <$> proveBuilder
                    (Qualified (Just mod.name) ident)
                    expr
                  _, _ -> Nothing
              )
              mod.bindings
          )
      in
        if Map.isEmpty builders then unchanged mod
        else fuseModule mod builders

fuseModule :: BackendModule -> Map Ident ThunkPlan -> Result
fuseModule mod builders =
  let
    prefix = freshPrefixFor "__pypurs_fuse_" mod
    guardPrefix = freshPrefixFor "__pypurs_force_" mod
    renamed = privateName prefix
    guarded = privateName guardPrefix
    stepGroup group = do
      before <- get
      newBindings <- traverse
        ( \(Tuple name expr) ->
            if bounded Budget.scanNodes expr then
              Tuple name <$> scan mod.name prefix guardPrefix builders Set.empty expr
            else
              pure (Tuple name expr)
        )
        group.bindings
      after <- get
      let
        addedWorkers = Set.toUnfoldable (Set.difference after.workers before.workers) :: Array Ident
        addedGuards = Set.toUnfoldable (Set.difference after.guards before.guards) :: Array Ident
        workerGroups = A.mapMaybe (mkWorkerGroup mod.name builders renamed) addedWorkers
        guardGroups = A.mapMaybe (mkGuardGroup mod.name builders renamed guarded) addedGuards
      pure (workerGroups <> guardGroups <> [ group { bindings = newBindings } ])
    Tuple groupChunks selected = runState
      (traverse stepGroup mod.bindings)
      { fuel: Budget.stateFuel, workers: Set.empty, guards: Set.empty }
    renamedWorkers = Set.map renamed selected.workers
  in
    if Set.isEmpty renamedWorkers then unchanged mod
    else
      { module_: mod { bindings = A.concat groupChunks }
      , privateNames: Set.union renamedWorkers (Set.map guarded selected.guards)
      }

mkWorkerGroup
  :: ModuleName
  -> Map Ident ThunkPlan
  -> (Ident -> Ident)
  -> Ident
  -> Maybe (BackendBindingGroup Ident NeutralExpr)
mkWorkerGroup modName builders renamed ident = do
  plan <- Map.lookup ident builders
  let name = renamed ident
  pure
    { recursive: true
    , bindings:
        [ Tuple name
            (makeTypedWorkerWithBody plan.valType (Qualified (Just modName) name) plan.stepBody)
        ]
    }

mkGuardGroup
  :: ModuleName
  -> Map Ident ThunkPlan
  -> (Ident -> Ident)
  -> (Ident -> Ident)
  -> Ident
  -> Maybe (BackendBindingGroup Ident NeutralExpr)
mkGuardGroup modName builders renamed guarded ident = do
  plan <- Map.lookup ident builders
  pure
    { recursive: false
    , bindings:
        [ Tuple (guarded ident)
            ( makeGuard plan.valType
                (Qualified (Just modName) ident)
                (Qualified (Just modName) (renamed ident))
            )
        ]
    }
