-- | Type-directed candidate discovery and closure analysis for
-- | `Pypurs.CodeGen.ClosedRegion`.
module Pypurs.CodeGen.ClosedRegion.Analyze
  ( FnSig
  , CandidateSet
  , collectCandidates
  , discoverClosedFns
  , extractSignature
  , isPrimScalarType
  , usesRegionType
  , exprUsesRegionCtor
  , regIdent
  ) where

import Prelude

import Data.Array as Array
import Data.Array.NonEmpty as NEA
import Data.Foldable (all, any, foldl)
import Data.Map (Map)
import Data.Map as Map
import Data.Maybe (Maybe(..), fromMaybe)
import Data.Newtype (unwrap)
import Data.Set (Set)
import Data.Set as Set
import Data.Tuple (Tuple(..), snd)
import Pypurs.CodeGen.Convert.Env (CtorMetaMap, RegionCtor(..))
import PureScript.Backend.Optimizer.Convert (BackendModule)
import PureScript.Backend.Optimizer.CoreFn
  ( ExprType(..)
  , Ident(..)
  , Literal(..)
  , ModuleName(..)
  , ProperName(..)
  , Qualified(..)
  )
import PureScript.Backend.Optimizer.Semantics (CtorMeta, NeutralExpr(..))
import PureScript.Backend.Optimizer.Syntax
  ( BackendAccessor(..)
  , BackendOperator(..)
  , BackendOperator1(..)
  , BackendSyntax(..)
  , Level
  , Pair(..)
  )
import PureScript.Backend.Optimizer.Syntax as Syn

type FnSig =
  { args :: Array ExprType
  , ret :: ExprType
  , tvars :: Set String
  }

type CandidateSet =
  { ctors :: Map (Qualified Ident) RegionCtor
  , typeKeys :: Set String
  }

regIdent :: Ident -> Ident
regIdent (Ident s) = Ident ("__pypurs_reg_" <> s)

-- | Discover module-local enum ADTs, module-local `{Nullary, NonNullary}` 2-ctor
-- | sum ADTs, and imported `Data.List.Types.List` (`Nil` / `Cons`).
collectCandidates :: BackendModule -> CtorMetaMap -> CandidateSet
collectCandidates mod ctorMeta =
  let
    fromLocal = foldl addDataType { ctors: Map.empty, typeKeys: Set.empty }
      (Map.toUnfoldable mod.dataTypes :: Array (Tuple _ _))
    nilQ = Qualified (Just (ModuleName "Data.List.Types")) (Ident "Nil")
    consQ = Qualified (Just (ModuleName "Data.List.Types")) (Ident "Cons")
  in
    if Map.member nilQ ctorMeta && Map.member consQ ctorMeta then
      { ctors: Map.insert nilQ RegionNullary (Map.insert consQ RegionData fromLocal.ctors)
      , typeKeys: Set.insert "Data.List.Types.List" fromLocal.typeKeys
      }
    else
      fromLocal
  where
  modStr = unwrap mod.name
  addDataType acc (Tuple (ProperName tn) dm) =
    let
      typeKey = modStr <> "." <> tn
      ctorsArr = Map.toUnfoldable dm.constructors :: Array (Tuple Ident CtorMeta)
    in
      if
        Array.length ctorsArr >= 2
          && all (\(Tuple _ m) -> Array.null m.fields) ctorsArr then
        { ctors: foldl
            (\c (Tuple cid m) -> Map.insert (Qualified (Just mod.name) cid) (RegionEnum m.tag) c)
            acc.ctors
            ctorsArr
        , typeKeys: Set.insert typeKey acc.typeKeys
        }
      else case ctorsArr of
        [ Tuple idA mA, Tuple idB mB ]
          | Array.null mA.fields && not (Array.null mB.fields) ->
              { ctors: Map.insert (Qualified (Just mod.name) idA) RegionNullary
                  (Map.insert (Qualified (Just mod.name) idB) RegionData acc.ctors)
              , typeKeys: Set.insert typeKey acc.typeKeys
              }
          | Array.null mB.fields && not (Array.null mA.fields) ->
              { ctors: Map.insert (Qualified (Just mod.name) idB) RegionNullary
                  (Map.insert (Qualified (Just mod.name) idA) RegionData acc.ctors)
              , typeKeys: Set.insert typeKey acc.typeKeys
              }
        _ -> acc

isPrimScalarType :: ExprType -> Boolean
isPrimScalarType = case _ of
  Int -> true
  Number -> true
  String -> true
  Char -> true
  Boolean -> true
  Unit -> true
  _ -> false

isClosedType :: Set String -> Set String -> ExprType -> Boolean
isClosedType typeKeys tvars = go
  where
  go = case _ of
    t | isPrimScalarType t -> true
    TypeVar v | Set.member v tvars -> true
    ADT key _ args | Set.member key typeKeys -> all go args
    Func args ret -> all go args && go ret
    _ -> false

usesRegionType :: Set String -> ExprType -> Boolean
usesRegionType typeKeys = go
  where
  go = case _ of
    ADT key _ args -> Set.member key typeKeys || any go args
    Func args ret -> any go args || go ret
    _ -> false

extractSignature :: NeutralExpr -> Maybe FnSig
extractSignature = case _ of
  NeutralExpr (Typed ty _) -> flattenForAll Set.empty ty
  NeutralExpr (Syn.TypeApp inner _) -> extractSignature inner
  _ -> Nothing

flattenForAll :: Set String -> ExprType -> Maybe FnSig
flattenForAll tvars = case _ of
  ForAll vs inner -> flattenForAll (Set.union tvars (Set.fromFoldable vs)) inner
  Func args ret ->
    let
      Tuple more finalRet = peelMore ret
    in
      Just { args: args <> more, ret: finalRet, tvars }
  _ -> Nothing
  where
  peelMore = case _ of
    Func a r ->
      let
        Tuple rest f = peelMore r
      in
        Tuple (a <> rest) f
    other -> Tuple [] other

-- | Greatest-fixpoint discovery of top-level same-module functions whose types
-- | and bodies are 100% closed with respect to `cands` (never crossing FFI,
-- | external functions, unknown callbacks, records, or arrays).
discoverClosedFns :: BackendModule -> CandidateSet -> Map Ident FnSig
discoverClosedFns mod cands =
  let
    foreigns = Map.keys mod.foreign
    allBindings = mod.bindings >>= _.bindings
    exprMap = Map.fromFoldable allBindings
    initial = foldl
      ( \acc (Tuple id_ expr) ->
          if Set.member id_ foreigns || isCtorBinding expr then acc
          else case extractSignature expr of
            Just sig
              | not (Array.null sig.args)
              , isClosedType cands.typeKeys sig.tvars (Func sig.args sig.ret)
              , all (not <<< isFuncType) sig.args ->
                  Map.insert id_ sig acc
            _ -> acc
      )
      Map.empty
      allBindings
  in
    fixpoint mod.name foreigns cands exprMap initial

isFuncType :: ExprType -> Boolean
isFuncType = case _ of
  Func _ _ -> true
  _ -> false

isCtorBinding :: NeutralExpr -> Boolean
isCtorBinding = case _ of
  NeutralExpr (Typed _ inner) -> isCtorBinding inner
  NeutralExpr (CtorDef _ _ _ _) -> true
  _ -> false

fixpoint
  :: ModuleName
  -> Set Ident
  -> CandidateSet
  -> Map Ident NeutralExpr
  -> Map Ident FnSig
  -> Map Ident FnSig
fixpoint modName foreigns cands exprMap cur =
  let
    keys = Map.keys cur
    next = Map.filterWithKey
      ( \id_ _ -> case Map.lookup id_ exprMap of
          Just expr -> bodyIsClosed modName foreigns keys cands.ctors Set.empty expr
          Nothing -> false
      )
      cur
  in
    if Map.size next == Map.size cur then next
    else fixpoint modName foreigns cands exprMap next

bodyIsClosed
  :: ModuleName
  -> Set Ident
  -> Set Ident
  -> Map (Qualified Ident) RegionCtor
  -> Set Level
  -> NeutralExpr
  -> Boolean
bodyIsClosed modName foreigns closedSet candCtors = go
  where
  go localFns (NeutralExpr syn) = case syn of
    Typed _ inner -> go localFns inner
    Syn.TypeApp inner _ -> go localFns inner
    Lit lit -> isScalarLit lit
    Local _ _ -> true
    Var qual -> isAllowedVar modName foreigns closedSet candCtors qual
    CtorSaturated qual _ _ _ fields ->
      Map.member (resolveQual modName qual) candCtors && all (\(Tuple _ e) -> go localFns e) fields
    Abs _ body -> go localFns body
    UncurriedAbs _ body -> go localFns body
    App fn args -> isAllowedCallee go modName foreigns closedSet localFns fn && all (go localFns)
      (NEA.toArray args)
    UncurriedApp fn args -> isAllowedCallee go modName foreigns closedSet localFns fn && all
      (go localFns)
      args
    Accessor target (GetCtorField qual _ _ _ _ _) ->
      Map.member (resolveQual modName qual) candCtors && go localFns target
    Accessor _ _ -> false
    PrimOp (Op1 (OpIsTag qual) a) ->
      Map.member (resolveQual modName qual) candCtors && go localFns a
    PrimOp (Op1 _ a) -> go localFns a
    PrimOp (Op2 _ a b) -> go localFns a && go localFns b
    Branch pairs def ->
      all (\(Pair c b) -> go localFns c && go localFns b) (NEA.toArray pairs) && go localFns def
    Let _ lvl val body ->
      go localFns val && go (if isAbsExpr val then Set.insert lvl localFns else localFns) body
    LetRec lvl bs body ->
      let
        lf' = Set.insert lvl localFns
      in
        all (\(Tuple _ v) -> go lf' v) (NEA.toArray bs) && go lf' body
    Fail _ -> true
    PrimUndefined -> true
    _ -> false

isScalarLit :: forall a. Literal a -> Boolean
isScalarLit = case _ of
  LitInt _ -> true
  LitNumber _ -> true
  LitString _ -> true
  LitChar _ -> true
  LitBoolean _ -> true
  _ -> false

isAllowedVar
  :: ModuleName
  -> Set Ident
  -> Set Ident
  -> Map (Qualified Ident) RegionCtor
  -> Qualified Ident
  -> Boolean
isAllowedVar modName foreigns closedSet candCtors qual =
  case Map.lookup (resolveQual modName qual) candCtors of
    Just (RegionEnum _) -> true
    Just RegionNullary -> true
    Just RegionData -> false
    Nothing -> case qual of
      Qualified (Just mn) id_ | mn == modName -> Set.member id_ closedSet && not
        (Set.member id_ foreigns)
      Qualified Nothing id_ -> Set.member id_ closedSet && not (Set.member id_ foreigns)
      _ -> false

isAllowedCallee
  :: (Set Level -> NeutralExpr -> Boolean)
  -> ModuleName
  -> Set Ident
  -> Set Ident
  -> Set Level
  -> NeutralExpr
  -> Boolean
isAllowedCallee go modName foreigns closedSet localFns fn = case peelExpr fn of
  Var qual -> case qual of
    Qualified (Just mn) id_ | mn == modName -> Set.member id_ closedSet && not
      (Set.member id_ foreigns)
    Qualified Nothing id_ -> Set.member id_ closedSet && not (Set.member id_ foreigns)
    _ -> false
  Local _ lvl -> Set.member lvl localFns
  App inner args -> isAllowedCallee go modName foreigns closedSet localFns inner && all
    (go localFns)
    (NEA.toArray args)
  _ -> false

peelExpr :: NeutralExpr -> BackendSyntax NeutralExpr
peelExpr = case _ of
  NeutralExpr (Typed _ inner) -> peelExpr inner
  NeutralExpr (Syn.TypeApp inner _) -> peelExpr inner
  NeutralExpr syn -> syn

isAbsExpr :: NeutralExpr -> Boolean
isAbsExpr e = case peelExpr e of
  Abs _ _ -> true
  UncurriedAbs _ _ -> true
  _ -> false

resolveQual :: ModuleName -> Qualified Ident -> Qualified Ident
resolveQual curMod (Qualified mbMod id_) = Qualified (Just (fromMaybe curMod mbMod)) id_

exprUsesRegionCtor :: ModuleName -> Map (Qualified Ident) RegionCtor -> NeutralExpr -> Boolean
exprUsesRegionCtor curMod candCtors = go
  where
  go (NeutralExpr syn) = case syn of
    Var qual -> Map.member (resolveQual curMod qual) candCtors
    CtorSaturated qual _ _ _ fs ->
      Map.member (resolveQual curMod qual) candCtors || any (go <<< snd) fs
    Accessor t (GetCtorField qual _ _ _ _ _) ->
      Map.member (resolveQual curMod qual) candCtors || go t
    PrimOp (Op1 (OpIsTag qual) a) ->
      Map.member (resolveQual curMod qual) candCtors || go a
    other -> any go other
