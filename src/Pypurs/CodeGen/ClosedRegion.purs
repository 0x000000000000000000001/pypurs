-- | Type-directed Closed ADT Region specialization: clones closed helper
-- | clusters using unboxed enum ints and nullable `{Nullary -> None, Data ->
-- | (f0, ...)}` layouts for scalar-returning entry expressions while keeping
-- | every public export and FFI boundary 100% boxed.
module Pypurs.CodeGen.ClosedRegion
  ( RegionPlan
  , emptyRegionPlan
  , planClosedRegions
  ) where

import Prelude

import Control.Monad.State (State, get, modify_, runState)
import Data.Array as Array
import Data.Array.NonEmpty as NEA
import Data.Foldable (foldl)
import Data.Map (Map)
import Data.Map as Map
import Data.Maybe (Maybe(..), fromMaybe)
import Data.Set (Set)
import Data.Set as Set
import Data.Traversable (traverse)
import Data.Tuple (Tuple(..), fst)
import Pypurs.CodeGen.ClosedRegion.Analyze
  ( CandidateSet
  , FnSig
  , collectCandidates
  , discoverClosedFns
  , exprUsesRegionCtor
  , isPrimScalarType
  , regIdent
  , usesRegionType
  )
import Pypurs.CodeGen.Convert.Env (CtorMetaMap, RegionCtor(..))
import Pypurs.TastPass.Common.NeutralExpr (collectFlatApps)
import PureScript.Backend.Optimizer.Convert (BackendBindingGroup, BackendModule)
import PureScript.Backend.Optimizer.CoreFn
  ( ExprType(..)
  , Ident(..)
  , Literal(..)
  , ModuleName
  , Qualified(..)
  )
import PureScript.Backend.Optimizer.Semantics (NeutralExpr(..))
import PureScript.Backend.Optimizer.Syntax
  ( BackendOperator(..)
  , BackendOperator1(..)
  , BackendOperator2(..)
  , BackendSyntax(..)
  , Level
  )
import PureScript.Backend.Optimizer.Syntax as Syn

type RegionPlan =
  { module_ :: BackendModule
  , regionCtors :: Map (Qualified Ident) RegionCtor
  , regionGroupIds :: Set Ident
  }

emptyRegionPlan :: BackendModule -> RegionPlan
emptyRegionPlan mod =
  { module_: mod
  , regionCtors: Map.empty
  , regionGroupIds: Set.empty
  }

type RewriteState =
  { nextEntry :: Int
  , wrappers :: Array (Tuple Ident NeutralExpr)
  , directCalls :: Set Ident
  }

planClosedRegions :: CtorMetaMap -> BackendModule -> RegionPlan
planClosedRegions ctorMeta mod =
  let
    cands = collectCandidates mod ctorMeta
  in
    if Map.isEmpty cands.ctors then emptyRegionPlan mod
    else
      let
        closedFns = discoverClosedFns mod cands
      in
        if Map.isEmpty closedFns then emptyRegionPlan mod
        else buildPlan mod cands closedFns

buildPlan :: BackendModule -> CandidateSet -> Map Ident FnSig -> RegionPlan
buildPlan mod cands closedFns =
  let
    Tuple rewrittenGroups finalSt = runState
      (traverse (rewriteGroup mod.name cands closedFns) mod.bindings)
      { nextEntry: 0, wrappers: [], directCalls: Set.empty }
  in
    if Array.null finalSt.wrappers then emptyRegionPlan mod
    else
      let
        exprMap = Map.fromFoldable (mod.bindings >>= _.bindings)
        neededClones = computeReachable mod.name (Map.keys closedFns) exprMap finalSt.directCalls
        cloneIds = Set.map regIdent neededClones
        wrapperIds = Set.fromFoldable (map fst finalSt.wrappers)
        regionGroupIds = Set.union cloneIds wrapperIds
        finalBindings = assembleBindings mod.name neededClones (Map.keys closedFns) rewrittenGroups
      in
        { module_: mod { bindings = finalBindings }
        , regionCtors: cands.ctors
        , regionGroupIds
        }

type GroupWithWrappers =
  { orig :: BackendBindingGroup Ident NeutralExpr
  , wrappers :: Array (Tuple Ident NeutralExpr)
  }

rewriteGroup
  :: ModuleName
  -> CandidateSet
  -> Map Ident FnSig
  -> BackendBindingGroup Ident NeutralExpr
  -> State RewriteState GroupWithWrappers
rewriteGroup modName cands closedFns grp = do
  stBefore <- get
  let startCount = Array.length stBefore.wrappers
  bindings' <- traverse
    (\(Tuple id_ e) -> Tuple id_ <$> rewriteExpr modName cands closedFns e)
    grp.bindings
  stAfter <- get
  let added = Array.drop startCount stAfter.wrappers
  pure { orig: grp { bindings = bindings' }, wrappers: added }

rewriteExpr
  :: ModuleName
  -> CandidateSet
  -> Map Ident FnSig
  -> NeutralExpr
  -> State RewriteState NeutralExpr
rewriteExpr modName cands closedFns = go
  where
  go expr@(NeutralExpr syn) = case tryMatchEntry modName cands closedFns expr of
    Just match -> do
      st <- get
      let wId = Ident ("__pypurs_reg_entry_" <> show st.nextEntry)
      let body = rewriteClosedCalls modName (Map.keys closedFns) expr
      let
        wrapperExpr = case NEA.fromArray match.caps of
          Nothing -> body
          Just ps -> NeutralExpr (Abs ps body)
        callExpr = case NEA.fromArray match.caps of
          Nothing -> NeutralExpr (Var (Qualified (Just modName) wId))
          Just ps ->
            NeutralExpr
              ( App (NeutralExpr (Var (Qualified (Just modName) wId)))
                  (map (\(Tuple mbId lvl) -> NeutralExpr (Local mbId lvl)) ps)
              )
      modify_ \s -> s
        { nextEntry = s.nextEntry + 1
        , wrappers = Array.snoc s.wrappers (Tuple wId wrapperExpr)
        , directCalls = Set.union s.directCalls match.called
        }
      pure callExpr
    Nothing -> NeutralExpr <$> traverse go syn

type EntryMatch =
  { caps :: Array (Tuple (Maybe Ident) Level)
  , called :: Set Ident
  }

tryMatchEntry
  :: ModuleName -> CandidateSet -> Map Ident FnSig -> NeutralExpr -> Maybe EntryMatch
tryMatchEntry modName cands closedFns expr =
  let
    Tuple head args = collectFlatApps expr
  in
    case peelHead head of
      Var qual
        | Just rootFn <- sameModIdent modName qual
        , Just sig <- Map.lookup rootFn closedFns
        , isPrimScalarType sig.ret
        , Array.length args == Array.length sig.args
        , usesRegionType cands.typeKeys (Func sig.args sig.ret)
            || exprUsesRegionCtor modName cands.ctors expr ->
            checkArgList modName cands closedFns sig.args args
              <#> \r -> { caps: dedupLocals r.caps, called: Set.insert rootFn r.called }
      _ -> Nothing

checkArgList
  :: ModuleName
  -> CandidateSet
  -> Map Ident FnSig
  -> Array ExprType
  -> Array NeutralExpr
  -> Maybe EntryMatch
checkArgList modName cands closedFns tys args =
  foldl step (Just { caps: [], called: Set.empty }) (Array.zip tys args)
  where
  step mbAcc (Tuple ty arg) = do
    acc <- mbAcc
    r <- checkClosedArg modName cands closedFns ty arg
    pure { caps: acc.caps <> r.caps, called: Set.union acc.called r.called }

checkClosedArg
  :: ModuleName
  -> CandidateSet
  -> Map Ident FnSig
  -> ExprType
  -> NeutralExpr
  -> Maybe EntryMatch
checkClosedArg modName cands closedFns expectedTy expr = case peelHead expr of
  Lit lit -> case lit of
    LitInt _ -> Just { caps: [], called: Set.empty }
    LitNumber _ -> Just { caps: [], called: Set.empty }
    LitString _ -> Just { caps: [], called: Set.empty }
    LitChar _ -> Just { caps: [], called: Set.empty }
    LitBoolean _ -> Just { caps: [], called: Set.empty }
    _ -> Nothing
  Local mbId lvl | isPrimScalarType expectedTy ->
    Just { caps: [ Tuple mbId lvl ], called: Set.empty }
  Var qual ->
    case Map.lookup (resolveQual modName qual) cands.ctors of
      Just (RegionEnum _) -> Just { caps: [], called: Set.empty }
      Just RegionNullary -> Just { caps: [], called: Set.empty }
      _ -> Nothing
  CtorSaturated qual _ _ _ fields | Map.member (resolveQual modName qual) cands.ctors ->
    foldl
      ( \mbAcc (Tuple _ fe) -> do
          acc <- mbAcc
          r <- checkClosedArgAny modName cands closedFns fe
          pure { caps: acc.caps <> r.caps, called: Set.union acc.called r.called }
      )
      (Just { caps: [], called: Set.empty })
      fields
  PrimOp (Op1 op a) | Just argTy <- scalarOp1ArgType op expectedTy ->
    checkClosedArg modName cands closedFns argTy a
  PrimOp (Op2 op a b) | Just argTy <- scalarOp2ArgType op expectedTy -> do
    ra <- checkClosedArg modName cands closedFns argTy a
    rb <- checkClosedArg modName cands closedFns argTy b
    pure { caps: ra.caps <> rb.caps, called: Set.union ra.called rb.called }
  App _ _ ->
    let
      Tuple fn args = collectFlatApps expr
    in
      case peelHead fn of
        Var qual
          | Just g <- sameModIdent modName qual
          , Just sig <- Map.lookup g closedFns
          , Array.length args == Array.length sig.args ->
              checkArgList modName cands closedFns sig.args args
                <#> \r -> r { called = Set.insert g r.called }
        _ -> Nothing
  _ -> Nothing

scalarOp1ArgType :: BackendOperator1 -> ExprType -> Maybe ExprType
scalarOp1ArgType op expectedTy
  | not (isPrimScalarType expectedTy) = Nothing
  | otherwise = case op of
      OpBooleanNot -> Just Boolean
      OpIntBitNot -> Just Int
      OpIntNegate -> Just Int
      OpNumberNegate -> Just Number
      _ -> Nothing

scalarOp2ArgType :: BackendOperator2 -> ExprType -> Maybe ExprType
scalarOp2ArgType op expectedTy
  | not (isPrimScalarType expectedTy) = Nothing
  | otherwise = case op of
      OpBooleanAnd -> Just Boolean
      OpBooleanOr -> Just Boolean
      OpBooleanOrd _ -> Just Boolean
      OpCharOrd _ -> Just Char
      OpIntBitAnd -> Just Int
      OpIntBitOr -> Just Int
      OpIntBitXor -> Just Int
      OpIntBitShiftLeft -> Just Int
      OpIntBitShiftRight -> Just Int
      OpIntBitZeroFillShiftRight -> Just Int
      OpIntNum _ -> Just Int
      OpIntOrd _ -> Just Int
      OpNumberNum _ -> Just Number
      OpNumberOrd _ -> Just Number
      OpStringAppend -> Just String
      OpStringOrd _ -> Just String
      OpArrayIndex -> Nothing

checkClosedArgAny
  :: ModuleName -> CandidateSet -> Map Ident FnSig -> NeutralExpr -> Maybe EntryMatch
checkClosedArgAny modName cands closedFns expr = case expr of
  NeutralExpr (Typed ty _) -> checkClosedArg modName cands closedFns ty expr
  _ -> case peelHead expr of
    Lit _ -> checkClosedArg modName cands closedFns Int expr
    Var _ -> checkClosedArg modName cands closedFns Int expr
    CtorSaturated _ _ _ _ _ -> checkClosedArg modName cands closedFns Int expr
    App _ _ -> checkClosedArg modName cands closedFns Int expr
    _ -> Nothing

assembleBindings
  :: ModuleName
  -> Set Ident
  -> Set Ident
  -> Array GroupWithWrappers
  -> Array (BackendBindingGroup Ident NeutralExpr)
assembleBindings modName neededClones closedSet = Array.concatMap step
  where
  step { orig, wrappers } =
    let
      wrapperGrps = map (\b -> { bindings: [ b ], recursive: false }) wrappers
      hasClone = Array.any (\(Tuple id_ _) -> Set.member id_ neededClones) orig.bindings
      cloneGrps =
        if not hasClone then []
        else
          [ orig
              { bindings = map
                  ( \(Tuple id_ e) ->
                      Tuple (regIdent id_) (rewriteClosedCalls modName closedSet e)
                  )
                  orig.bindings
              }
          ]
    in
      cloneGrps <> wrapperGrps <> [ orig ]

rewriteClosedCalls :: ModuleName -> Set Ident -> NeutralExpr -> NeutralExpr
rewriteClosedCalls modName closedSet = go
  where
  go (NeutralExpr syn) = case syn of
    Var qual | Just id_ <- sameModIdent modName qual, Set.member id_ closedSet ->
      NeutralExpr (Var (Qualified (Just modName) (regIdent id_)))
    other -> NeutralExpr (map go other)

computeReachable :: ModuleName -> Set Ident -> Map Ident NeutralExpr -> Set Ident -> Set Ident
computeReachable modName closedSet exprMap = go
  where
  go visited =
    let
      expanded = foldl
        ( \acc id_ -> case Map.lookup id_ exprMap of
            Just e -> Set.union acc (collectSameModRefs modName closedSet e)
            Nothing -> acc
        )
        visited
        visited
    in
      if Set.size expanded == Set.size visited then visited else go expanded

collectSameModRefs :: ModuleName -> Set Ident -> NeutralExpr -> Set Ident
collectSameModRefs modName closedSet = go Set.empty
  where
  go acc (NeutralExpr syn) = case syn of
    Var qual | Just id_ <- sameModIdent modName qual, Set.member id_ closedSet ->
      Set.insert id_ acc
    other -> foldl go acc other

peelHead :: NeutralExpr -> BackendSyntax NeutralExpr
peelHead = case _ of
  NeutralExpr (Typed _ inner) -> peelHead inner
  NeutralExpr (Syn.TypeApp inner _) -> peelHead inner
  NeutralExpr syn -> syn

sameModIdent :: ModuleName -> Qualified Ident -> Maybe Ident
sameModIdent curMod = case _ of
  Qualified (Just mn) id_ | mn == curMod -> Just id_
  Qualified Nothing id_ -> Just id_
  _ -> Nothing

resolveQual :: ModuleName -> Qualified Ident -> Qualified Ident
resolveQual curMod (Qualified mbMod id_) = Qualified (Just (fromMaybe curMod mbMod)) id_

dedupLocals :: Array (Tuple (Maybe Ident) Level) -> Array (Tuple (Maybe Ident) Level)
dedupLocals = _.out <<< foldl step { seen: Set.empty, out: [] }
  where
  step st item@(Tuple _ lvl) =
    if Set.member lvl st.seen then st
    else { seen: Set.insert lvl st.seen, out: Array.snoc st.out item }
