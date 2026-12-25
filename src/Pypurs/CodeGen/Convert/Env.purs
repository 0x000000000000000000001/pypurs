-- | Shared CodeGen environment, constructor metadata, naming, and statement accumulator.
module Pypurs.CodeGen.Convert.Env
  ( CodegenOptions
  , CodegenRefType(..)
  , CodegenName
  , CodegenRef(..)
  , CtorInfo
  , CtorMetaMap
  , RegionCtor(..)
  , FnConv(..)
  , FnArityMap
  , LocalWorker
  , CodegenEnv(..)
  , TcoBinding
  , TcoCatch
  , TcoJoin
  , ReturnMode(..)
  , BlockMode
  , CodegenResult
  , defaultCodegenOptions
  , extractModuleCtors
  , pureMode
  , assignMode
  , effectMode
  , effectLoopMode
  , pushTcoScope
  , pushTcoJoin
  , noTco
  , boundTopLevel
  , genFresh
  , freshName
  , freshNames
  , freshBindingGroup
  , lazyTopLevel
  , renameLocal
  , renameTopLevel
  , localIdent
  , asUncurriedIdent
  , asEffectIdent
  , asTcoMutualIdent
  , workerIdentFor
  , registerTopWorker
  , registerLocalWorker
  , lookupPureWorker
  , lookupEffectWorker
  , codegenName
  , localVar
  ) where

import Prelude

import Data.Array as Array
import Data.Array.NonEmpty (NonEmptyArray)
import Data.Array.NonEmpty as NonEmptyArray
import Data.Foldable (foldMap, foldl)
import Data.List as List
import Data.Map (Map)
import Data.Map as Map
import Data.Maybe (Maybe(..), fromMaybe)
import Data.Newtype (unwrap)
import Data.Set (Set)
import Data.Set as Set
import Data.String as String
import Data.Traversable (class Traversable, Accum, mapAccumL)
import Data.Tuple (Tuple(..))
import Pypurs.PyAst (PyExpr(..), PyIdent(..), PyModule)
import Pypurs.PyAst.Names (escapeIdent)
import PureScript.Backend.Optimizer.Codegen.Tco
  ( LocalRef
  , TcoExpr(..)
  , TcoScope
  , TcoScopeItem
  )
import PureScript.Backend.Optimizer.Convert (BackendModule)
import PureScript.Backend.Optimizer.CoreFn (Ident(..), ModuleName, Qualified(..))
import PureScript.Backend.Optimizer.Semantics (CtorMeta)
import PureScript.Backend.Optimizer.Syntax (BackendSyntax(..), Level(..))

type CodegenOptions =
  { devMode :: Boolean
  , privateNames :: Set Ident
  }

defaultCodegenOptions :: CodegenOptions
defaultCodegenOptions =
  { devMode: false
  , privateNames: Set.empty
  }

data CodegenRefType = RefStrict | RefLazy

type CodegenName = Tuple Ident CodegenRefType

data CodegenRef = CodegenLocal (Maybe Ident) Level | CodegenTopLevel Ident

derive instance Eq CodegenRef
derive instance Ord CodegenRef

type CtorInfo =
  { size :: Int
  , tag :: Int
  , arity :: Int
  , isEnum :: Boolean
  }

type CtorMetaMap = Map (Qualified Ident) CtorInfo

data RegionCtor = RegionEnum Int | RegionNullary | RegionData

derive instance Eq RegionCtor

data FnConv = FnPureUncurried Int | FnEffectDirect Int

derive instance Eq FnConv

type FnArityMap = Map (Qualified Ident) FnConv

type LocalWorker =
  { worker :: PyIdent
  , conv :: FnConv
  }

newtype CodegenEnv = CodegenEnv
  { bound :: Map Ident Int
  , currentModule :: ModuleName
  , foreignIdents :: Set Ident
  , ctorMeta :: CtorMetaMap
  , activeRegion :: Map (Qualified Ident) RegionCtor
  , globalConvs :: FnArityMap
  , localConvs :: Map CodegenRef LocalWorker
  , names :: Map CodegenRef CodegenName
  , options :: CodegenOptions
  }

type TcoBinding =
  { arguments :: NonEmptyArray (Tuple (Maybe Ident) Level)
  , body :: TcoExpr
  , name :: Ident
  }

type TcoJoin =
  { curried :: Boolean
  , arguments :: Array (Tuple (Maybe Ident) Level)
  , body :: TcoExpr
  }

data ReturnMode = Return | AssignTo PyIdent | Discard | Continue | UntilBreak

derive instance Eq ReturnMode

type TcoCatch =
  { ident :: Ident
  , isMulti :: Boolean
  , maxArgs :: Int
  }

type BlockMode =
  { effect :: Boolean
  , return :: ReturnMode
  , tco :: Boolean
  , directTco :: Boolean
  , currentLoop :: Maybe Ident
  , loopParams :: Maybe (Array PyIdent)
  , tcoCatch :: Maybe TcoCatch
  , tcoScope :: TcoScope
  , tcoJoins :: Set LocalRef
  }

type CodegenResult =
  { pyModule :: PyModule
  , arities :: FnArityMap
  }

extractModuleCtors :: BackendModule -> CtorMetaMap
extractModuleCtors mod =
  foldl
    ( \acc dm ->
        let
          ctorsArr = Map.toUnfoldable dm.constructors :: Array (Tuple Ident CtorMeta)
          isEnum =
            unwrap mod.name == "Data.Ordering"
              && Array.length ctorsArr >= 2
              && Array.all (\(Tuple _ meta) -> Array.null meta.fields) ctorsArr
        in
          foldl
            ( \acc2 (Tuple ctorIdent meta) ->
                Map.insert (Qualified (Just mod.name) ctorIdent)
                  { size: Array.length ctorsArr
                  , tag: meta.tag
                  , arity: Array.length meta.fields
                  , isEnum
                  }
                  acc2
            )
            acc
            ctorsArr
    )
    Map.empty
    (Array.fromFoldable (Map.values mod.dataTypes))

pureMode :: BlockMode
pureMode =
  { effect: false
  , return: Return
  , tco: false
  , directTco: false
  , currentLoop: Nothing
  , loopParams: Nothing
  , tcoCatch: Nothing
  , tcoScope: List.Nil
  , tcoJoins: Set.empty
  }

assignMode :: PyIdent -> BlockMode
assignMode target = pureMode { return = AssignTo target }

effectMode :: BlockMode
effectMode = pureMode { effect = true }

effectLoopMode :: BlockMode
effectLoopMode = effectMode { return = Continue }

pushTcoScope :: TcoScopeItem -> BlockMode -> BlockMode
pushTcoScope scopeItem mode = mode { tco = true, tcoScope = List.Cons scopeItem mode.tcoScope }

pushTcoJoin :: LocalRef -> BlockMode -> BlockMode
pushTcoJoin ref mode = mode { tcoJoins = Set.insert ref mode.tcoJoins }

noTco :: BlockMode -> BlockMode
noTco = _
  { tco = false
  , directTco = false
  , currentLoop = Nothing
  , loopParams = Nothing
  , tcoCatch = Nothing
  , tcoScope = List.Nil
  , tcoJoins = Set.empty
  }

boundTopLevel :: Ident -> CodegenEnv -> CodegenEnv
boundTopLevel ident (CodegenEnv env) =
  CodegenEnv env { bound = Map.insert ident 1 env.bound }

genFresh :: String -> CodegenEnv -> Tuple PyIdent CodegenEnv
genFresh base (CodegenEnv env) =
  let
    key = Ident ("_" <> base)
  in
    case Map.lookup key env.bound of
      Nothing ->
        Tuple (PyGenIdent ("_" <> base)) (CodegenEnv env { bound = Map.insert key 1 env.bound })
      Just n ->
        Tuple (PyGenIdent ("_" <> base <> show n))
          (CodegenEnv env { bound = Map.insert key (n + 1) env.bound })

freshName :: CodegenRefType -> Maybe Ident -> Level -> CodegenEnv -> Tuple Ident CodegenEnv
freshName refType ident lvl (CodegenEnv env) =
  let
    base = foldMap unwrap ident
  in
    case Map.lookup (Ident base) env.bound of
      Nothing ->
        let
          fresh = if String.null base then Ident "_v0" else Ident base
          m1 = Map.insert (CodegenLocal ident lvl) (Tuple fresh refType) env.names
          m2 = case ident of
            Just _ -> Map.insert (CodegenLocal Nothing lvl) (Tuple fresh refType) m1
            Nothing -> m1
        in
          Tuple fresh $ CodegenEnv env { bound = Map.insert (Ident base) 1 env.bound, names = m2 }
      Just n ->
        let
          fresh = Ident (base <> "_" <> show n)
          m1 = Map.insert (CodegenLocal ident lvl) (Tuple fresh refType) env.names
          m2 = case ident of
            Just _ -> Map.insert (CodegenLocal Nothing lvl) (Tuple fresh refType) m1
            Nothing -> m1
        in
          Tuple fresh $ CodegenEnv env
            { bound = Map.insert (Ident base) (n + 1) env.bound, names = m2 }

freshNames
  :: forall f
   . Traversable f
  => CodegenRefType
  -> CodegenEnv
  -> f LocalRef
  -> Accum CodegenEnv (f Ident)
freshNames refType = mapAccumL \env' (Tuple ident level) ->
  let
    Tuple newIdent env'' = freshName refType ident level env'
  in
    { accum: env'', value: newIdent }

freshBindingGroup
  :: forall f a
   . Traversable f
  => CodegenRefType
  -> Level
  -> CodegenEnv
  -> f (Tuple Ident a)
  -> Accum CodegenEnv (f (Tuple Ident a))
freshBindingGroup refType level = mapAccumL \env' (Tuple ident binding) ->
  let
    Tuple newIdent env'' = freshName refType (Just ident) level env'
  in
    { accum: env'', value: Tuple newIdent binding }

lazyTopLevel :: Ident -> CodegenEnv -> CodegenEnv
lazyTopLevel ident (CodegenEnv env) =
  CodegenEnv env { names = Map.insert (CodegenTopLevel ident) (Tuple ident RefLazy) env.names }

renameLocal :: Maybe Ident -> Level -> CodegenEnv -> CodegenName
renameLocal ident lvl (CodegenEnv env) = case Map.lookup (CodegenLocal ident lvl) env.names of
  Just hit -> hit
  Nothing -> fromMaybe (Tuple (localIdent ident lvl) RefStrict)
    (Map.lookup (CodegenLocal Nothing lvl) env.names)

renameTopLevel :: Ident -> CodegenEnv -> CodegenName
renameTopLevel ident (CodegenEnv env) =
  fromMaybe (Tuple ident RefStrict) (Map.lookup (CodegenTopLevel ident) env.names)

localIdent :: Maybe Ident -> Level -> Ident
localIdent mbIdent (Level lvl) = case mbIdent of
  Nothing -> Ident ("_v" <> show lvl)
  Just (Ident s) -> Ident (s <> "_" <> show lvl)

asUncurriedIdent :: Ident -> PyIdent
asUncurriedIdent id_ = PySuffixedIdent id_ "u"

asEffectIdent :: Ident -> PyIdent
asEffectIdent id_ = PySuffixedIdent id_ "e"

asTcoMutualIdent :: NonEmptyArray Ident -> Ident
asTcoMutualIdent ids =
  Ident ("_tco_" <> String.joinWith "_" (map escapeIdent (NonEmptyArray.toArray ids)))

workerIdentFor :: Ident -> FnConv -> PyIdent
workerIdentFor ident = case _ of
  FnPureUncurried _ -> asUncurriedIdent ident
  FnEffectDirect _ -> asEffectIdent ident

registerTopWorker :: Ident -> FnConv -> CodegenEnv -> CodegenEnv
registerTopWorker ident conv (CodegenEnv env) =
  CodegenEnv env
    { globalConvs = Map.insert (Qualified (Just env.currentModule) ident) conv env.globalConvs }

registerLocalWorker :: CodegenRef -> PyIdent -> FnConv -> CodegenEnv -> CodegenEnv
registerLocalWorker ref worker conv (CodegenEnv env) =
  CodegenEnv env { localConvs = Map.insert ref { worker, conv } env.localConvs }

lookupPureWorker :: CodegenEnv -> TcoExpr -> Maybe { worker :: PyExpr, arity :: Int }
lookupPureWorker (CodegenEnv e) = case _ of
  TcoExpr _ (Typed _ inner) -> lookupPureWorker (CodegenEnv e) inner
  TcoExpr _ (Var qual@(Qualified mbMod ident)) ->
    case Map.lookup qual e.globalConvs of
      Just (FnPureUncurried n) ->
        let
          qMod = case mbMod of
            Just mn | mn == e.currentModule -> Nothing
            other -> other
        in
          Just { worker: PyVar (Qualified qMod (asUncurriedIdent ident)), arity: n }
      _ -> Nothing
  TcoExpr _ (Local mbId lvl) ->
    case Map.lookup (CodegenLocal mbId lvl) e.localConvs of
      Just { worker, conv: FnPureUncurried n } -> Just { worker: localVar worker, arity: n }
      _ -> Nothing
  _ -> Nothing

lookupEffectWorker :: CodegenEnv -> TcoExpr -> Maybe { worker :: PyExpr, arity :: Int }
lookupEffectWorker (CodegenEnv e) = case _ of
  TcoExpr _ (Typed _ inner) -> lookupEffectWorker (CodegenEnv e) inner
  TcoExpr _ (Var qual@(Qualified mbMod ident)) ->
    case Map.lookup qual e.globalConvs of
      Just (FnEffectDirect n) ->
        let
          qMod = case mbMod of
            Just mn | mn == e.currentModule -> Nothing
            other -> other
        in
          Just { worker: PyVar (Qualified qMod (asEffectIdent ident)), arity: n }
      _ -> Nothing
  TcoExpr _ (Local mbId lvl) ->
    case Map.lookup (CodegenLocal mbId lvl) e.localConvs of
      Just { worker, conv: FnEffectDirect n } -> Just { worker: localVar worker, arity: n }
      _ -> Nothing
  _ -> Nothing

codegenName :: CodegenName -> PyExpr
codegenName (Tuple ident refType) = case refType of
  RefStrict -> localVar (PyUserIdent ident)
  RefLazy -> PyCall (localVar (PySuffixedIdent ident "lazy")) []

localVar :: PyIdent -> PyExpr
localVar id_ = PyVar (Qualified Nothing id_)
