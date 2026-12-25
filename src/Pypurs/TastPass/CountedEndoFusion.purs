-- | Fuse closed iterated endofunction composition chains (e.g. Church-style
-- | builders and additive/multiplicative compositions applied to pure scalar
-- | `a -> a` callbacks across `Int`, `Number`, `String`, and `Boolean`) into
-- | guarded counted TCO loops. Preserves strict per-step evaluation order
-- | (no IEEE-754 reassociation) and falls back on negative depths or overflow.
module Pypurs.TastPass.CountedEndoFusion
  ( optimize
  , module Emit
  ) where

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
  , peel
  , require
  , scalarInput
  , typed
  , valueInput
  )
import Pypurs.TastPass.Common.ScalarWorker (makeTypedWorkerWithBody)
import Pypurs.TastPass.Common.Scope (descendLocals)
import Pypurs.TastPass.CountedEndoFusion.Discover
  ( Context
  , discoverProducers
  , level
  , oneAbs
  , sameModuleVar
  )
import Pypurs.TastPass.CountedEndoFusion.Emit (CountExpr(..), maxSafeInput) as Emit
import Pypurs.TastPass.CountedEndoFusion.Emit (CountExpr, makeGuard, maxSafeInput, unaryOf)
import Pypurs.TastPass.Protocol (Result, privateName, smallModule, unchanged)
import PureScript.Backend.Optimizer.Convert (BackendBindingGroup, BackendModule)
import PureScript.Backend.Optimizer.CoreFn (ExprType(..), Ident(..), Literal(..), Qualified(..))
import PureScript.Backend.Optimizer.Semantics (NeutralExpr(..))
import PureScript.Backend.Optimizer.Syntax
  ( BackendOperator(..)
  , BackendOperator1(..)
  , BackendOperator2(..)
  , BackendOperatorNum(..)
  , BackendSyntax(..)
  , Level(..)
  )

type Locals = Set Binder

isSupportedValType :: ExprType -> Boolean
isSupportedValType = case _ of
  Int -> true
  Number -> true
  String -> true
  Boolean -> true
  _ -> false

pureEndoBody :: ExprType -> NeutralExpr -> Maybe NeutralExpr
pureEndoBody valTy expr = do
  require
    (isSupportedValType valTy && bounded Budget.endoMaxArity expr && hasType (unaryOf valTy) expr)
  fn <- oneAbs expr
  require (hasType valTy fn.body)
  rewrite (level fn.binder) fn.body
  where
  valueRef = typed valTy (NeutralExpr (Local (Just (Ident "value")) (Level 1)))
  rewrite paramLvl e = case peel e of
    Local _ l | l == paramLvl -> Just valueRef
    Lit lit | litMatches valTy lit -> Just (typed valTy (NeutralExpr (Lit lit)))
    PrimOp (Op1 op a) | op1Matches valTy op -> do
      a' <- rewrite paramLvl a
      pure (typed valTy (NeutralExpr (PrimOp (Op1 op a'))))
    PrimOp (Op2 op a b) | op2Matches valTy op -> do
      a' <- rewrite paramLvl a
      b' <- rewrite paramLvl b
      pure (typed valTy (NeutralExpr (PrimOp (Op2 op a' b'))))
    _ -> Nothing

litMatches :: forall a. ExprType -> Literal a -> Boolean
litMatches valTy = case _ of
  LitInt _ -> valTy == Int
  LitNumber _ -> valTy == Number
  LitString _ -> valTy == String
  LitBoolean _ -> valTy == Boolean
  _ -> false

op1Matches :: ExprType -> BackendOperator1 -> Boolean
op1Matches valTy = case _ of
  OpIntNegate -> valTy == Int
  OpIntBitNot -> valTy == Int
  OpNumberNegate -> valTy == Number
  OpBooleanNot -> valTy == Boolean
  _ -> false

op2Matches :: ExprType -> BackendOperator2 -> Boolean
op2Matches valTy = case _ of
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

type Site =
  { workerName :: Ident
  , guardName :: Ident
  , origProd :: Ident
  , valType :: ExprType
  , countExpr :: CountExpr
  , maxN :: Int
  , stepBody :: NeutralExpr
  }

type ScanState = { fuel :: Int, nextSite :: Int, sites :: Array Site }

scan
  :: Context
  -> String
  -> String
  -> Map Ident CountExpr
  -> Locals
  -> NeutralExpr
  -> State ScanState NeutralExpr
scan ctx wPrefix gPrefix producers available expr@(NeutralExpr syntax) = do
  st <- get
  if st.fuel <= 0 then pure expr
  else do
    modify_ (\s -> s { fuel = s.fuel - 1 })
    case matchSite ctx producers available expr of
      Just m | A.length st.sites < Budget.workerLimit -> do
        let
          idx = st.nextSite
          wName = privateName wPrefix (Ident (show idx))
          gName = privateName gPrefix (Ident (show idx))
          site =
            { workerName: wName
            , guardName: gName
            , origProd: m.prodName
            , valType: m.valType
            , countExpr: m.countExpr
            , maxN: m.maxN
            , stepBody: m.stepBody
            }
        modify_ (\s -> s { nextSite = idx + 1, sites = A.snoc s.sites site })
        pure
          ( typed m.valType
              ( NeutralExpr
                  ( App (NeutralExpr (Var (Qualified (Just ctx.name) gName)))
                      (NEA.cons' m.count [ m.seed ])
                  )
              )
          )
      _ -> descendLocals (scan ctx wPrefix gPrefix producers) available syntax

matchSite
  :: Context
  -> Map Ident CountExpr
  -> Locals
  -> NeutralExpr
  -> Maybe
       { prodName :: Ident
       , valType :: ExprType
       , countExpr :: CountExpr
       , maxN :: Int
       , count :: NeutralExpr
       , seed :: NeutralExpr
       , stepBody :: NeutralExpr
       }
matchSite ctx producers available expr = do
  let Tuple fn args = collectFlatApps expr
  prodName <- sameModuleVar ctx fn
  countExpr <- Map.lookup prodName producers
  let maxN = maxSafeInput countExpr
  require (maxN >= 0)
  case args of
    [ count, cbExpr, seed ] -> do
      valTy <- inferSiteValType expr cbExpr seed
      require (isSupportedValType valTy)
      require (scalarInput available count && valueInput valTy available seed)
      stepBody <- pureEndoBody valTy cbExpr
      pure { prodName, valType: valTy, countExpr, maxN, count, seed, stepBody }
    _ -> Nothing

inferSiteValType :: NeutralExpr -> NeutralExpr -> NeutralExpr -> Maybe ExprType
inferSiteValType expr cbExpr seed = case exprTypeOf expr of
  Just ty -> Just ty
  Nothing -> case exprTypeOf cbExpr of
    Just (Func [ a ] b) | a == b -> Just a
    _ -> case exprTypeOf seed of
      Just ty -> Just ty
      Nothing -> case peel seed of
        Lit (LitInt _) -> Just Int
        Lit (LitNumber _) -> Just Number
        Lit (LitString _) -> Just String
        Lit (LitBoolean _) -> Just Boolean
        _ -> Nothing

optimize :: BackendModule -> Result
optimize mod
  | not (smallModule mod) = unchanged mod
  | otherwise =
      let
        ctx = { name: mod.name, originals: Map.fromFoldable (A.concatMap _.bindings mod.bindings) }
        producers = discoverProducers ctx mod
      in
        if Map.isEmpty producers then unchanged mod
        else emitModule mod ctx producers

emitModule :: BackendModule -> Context -> Map Ident CountExpr -> Result
emitModule mod ctx producers =
  let
    wPrefix = freshPrefixFor "__pypurs_endo_w_" mod
    gPrefix = freshPrefixFor "__pypurs_endo_g_" mod
    mkSiteGroups s =
      [ { recursive: true
        , bindings:
            [ Tuple s.workerName
                ( makeTypedWorkerWithBody s.valType (Qualified (Just mod.name) s.workerName)
                    s.stepBody
                )
            ]
        }
      , { recursive: false
        , bindings:
            [ Tuple s.guardName
                ( makeGuard s.valType
                    (Qualified (Just mod.name) s.origProd)
                    (Qualified (Just mod.name) s.workerName)
                    s.countExpr
                    s.maxN
                    s.stepBody
                )
            ]
        }
      ]

    stepGroup
      :: BackendBindingGroup Ident NeutralExpr
      -> State ScanState (Array (BackendBindingGroup Ident NeutralExpr))
    stepGroup group = do
      before <- get
      newBindings <- traverse
        ( \(Tuple name expr) ->
            if bounded Budget.scanNodes expr then
              Tuple name <$> scan ctx wPrefix gPrefix producers Set.empty expr
            else
              pure (Tuple name expr)
        )
        group.bindings
      after <- get
      let newSites = A.drop (A.length before.sites) after.sites
      pure (A.concatMap mkSiteGroups newSites <> [ group { bindings = newBindings } ])
    Tuple groupChunks final = runState
      (traverse stepGroup mod.bindings)
      { fuel: Budget.stateFuel, nextSite: 0, sites: [] }
    wNames = Set.fromFoldable (map _.workerName final.sites)
    gNames = Set.fromFoldable (map _.guardName final.sites)
  in
    if A.null final.sites then unchanged mod
    else
      { module_: mod { bindings = A.concat groupChunks }
      , privateNames: Set.union wNames gNames
      }
