-- | Top-level PBO BackendModule to PyModule translator for pypurs.
module Pypurs.CodeGen.Convert
  ( codegenModule
  , module Env
  ) where

import Prelude

import Data.Array as Array
import Data.Array.NonEmpty (NonEmptyArray)
import Data.Array.NonEmpty as NonEmptyArray
import Data.Foldable (fold, foldl, foldr)
import Data.Map as Map
import Data.Maybe (Maybe(..), maybe)
import Data.Set (Set)
import Data.Set as Set
import Data.Tuple (Tuple(..), fst, uncurry)
import Pypurs.CodeGen.ClosedRegion (RegionPlan, emptyRegionPlan, planClosedRegions)
import Pypurs.CodeGen.Convert.Bindings (emitTopClassified, emitTopLazy)
import Pypurs.CodeGen.Convert.Env
  ( CodegenEnv(..)
  , CodegenOptions
  , CodegenRef(..)
  , CodegenResult
  , CtorMetaMap
  , FnArityMap
  , FnConv(..)
  , TcoBinding
  , asEffectIdent
  , asTcoMutualIdent
  , asUncurriedIdent
  , boundTopLevel
  , extractModuleCtors
  , lazyTopLevel
  , localVar
  , pureMode
  , registerTopWorker
  , workerIdentFor
  )
import Pypurs.CodeGen.Convert.Env
  ( CtorMetaMap
  , FnArityMap
  , defaultCodegenOptions
  , extractModuleCtors
  ) as Env
import Pypurs.CodeGen.Convert.Expr (classifyFn, codegenBlockStatements, isLazyBinding)
import Pypurs.CodeGen.Convert.Tco (codegenTcoMutualLoop, mkTcoLoopMode, toTcoBindings)
import Pypurs.CodeGen.Normalize (normalizeGroup)
import Pypurs.Foreign.Bridge (bridgeForeignExport)
import Pypurs.Foreign.Scan (PyFfiFileInfo)
import Pypurs.PyAst (PyExpr(..), PyIdent(..), PyStmt(..), collectStmtsUsage)
import PureScript.Backend.Optimizer.Codegen.Tco (TcoExpr, TcoRef(..))
import PureScript.Backend.Optimizer.Codegen.Tco as Tco
import PureScript.Backend.Optimizer.Convert (BackendBindingGroup, BackendModule)
import PureScript.Backend.Optimizer.CoreFn
  ( ExprType
  , Ident
  , ModuleName
  , ProperName
  , Qualified(..)
  , ReExport(..)
  )
import PureScript.Backend.Optimizer.Semantics (DataTypeMeta, NeutralExpr)

codegenModule
  :: CodegenOptions
  -> CtorMetaMap
  -> FnArityMap
  -> Maybe PyFfiFileInfo
  -> BackendModule
  -> CodegenResult
codegenModule options prevCtors prevArities mbFfiInfo modRaw =
  let
    ctorMeta = Map.union (extractModuleCtors modRaw) prevCtors
    regPlan = if options.devMode then emptyRegionPlan modRaw else planClosedRegions ctorMeta modRaw
    options' = options { privateNames = Set.union options.privateNames regPlan.regionGroupIds }
    mod = regPlan.module_ { bindings = map normalizeGroup regPlan.module_.bindings }
    foreignIdents = Map.keys mod.foreign
    topLevelBound =
      foldl
        (\bs { bindings } -> foldr (flip Map.insert 1 <<< fst) bs bindings)
        (foldr (flip Map.insert 1) Map.empty foreignIdents)
        mod.bindings
    env0 = CodegenEnv
      { bound: topLevelBound
      , currentModule: mod.name
      , foreignIdents
      , ctorMeta
      , activeRegion: Map.empty
      , globalConvs: prevArities
      , localConvs: Map.empty
      , names: Map.empty
      , options: options'
      }
    dataTypes = Map.toUnfoldable mod.dataTypes :: Array (Tuple ProperName DataTypeMeta)
    ctors = Array.concatMap (uncurry codegenCtorClasses) dataTypes
    foreignBuilt = buildForeignDecls mod.name mbFfiInfo (Map.toUnfoldable mod.foreign) env0
    built = foldl (stepTopGroup regPlan) foreignBuilt mod.bindings
  in
    assembleModule options' mod dataTypes foreignIdents ctors built

stepTopGroup
  :: RegionPlan -> TopGroupResult -> BackendBindingGroup Ident NeutralExpr -> TopGroupResult
stepTopGroup plan acc grp =
  let
    isRegGrp = Array.any (\(Tuple id_ _) -> Set.member id_ plan.regionGroupIds) grp.bindings
    CodegenEnv e0 = acc.env
    envIn = if isRegGrp then CodegenEnv (e0 { activeRegion = plan.regionCtors }) else acc.env
    res = codegenTopLevelBindingGroup envIn grp
    CodegenEnv e1 = res.env
    envOut = if isRegGrp then CodegenEnv (e1 { activeRegion = Map.empty }) else res.env
  in
    { env: envOut
    , stmts: acc.stmts <> res.stmts
    , workers: acc.workers <> res.workers
    , arities: Map.union res.arities acc.arities
    }

assembleModule
  :: CodegenOptions
  -> BackendModule
  -> Array (Tuple ProperName DataTypeMeta)
  -> Set Ident
  -> Array PyStmt
  -> TopGroupResult
  -> CodegenResult
assembleModule options mod _dataTypes foreignIdents ctors built =
  let
    usage = collectStmtsUsage (ctors <> built.stmts)
    localExportSet = Set.fromFoldable (map fst (mod.bindings >>= _.bindings))
    reExportsArr =
      dedupReExports (Set.union localExportSet foreignIdents) (Array.fromFoldable mod.reExports)
    reExportDeps = Set.fromFoldable (map _.mod reExportsArr)
    imports =
      Array.sort (Array.fromFoldable (Set.delete mod.name (Set.union usage.deps reExportDeps)))
    ctorClassIds = []
    localExports =
      ctorClassIds
        <> map PyUserIdent (Array.filter (isPublic options) (map fst (mod.bindings >>= _.bindings)))
        <> map PyUserIdent (Array.fromFoldable foreignIdents)
        <> Array.filter (isPublicPyIdent options) built.workers
    publicArities = Map.filterKeys (\(Qualified _ id_) -> isPublic options id_) built.arities
  in
    { pyModule:
        { name: mod.name
        , imports
        , hasForeign: not (Map.isEmpty mod.foreign)
        , usesRuntime: not (Set.isEmpty usage.runtimeHelpers)
        , runtimeHelpers: usage.runtimeHelpers
        , ctors
        , decls: built.stmts
        , localExports
        , foreignExports: Array.fromFoldable foreignIdents
        , reExports: reExportsArr
        }
    , arities: publicArities
    }

buildForeignDecls
  :: ModuleName
  -> Maybe PyFfiFileInfo
  -> Array (Tuple Ident (Maybe ExprType))
  -> CodegenEnv
  -> { env :: CodegenEnv, stmts :: Array PyStmt, workers :: Array PyIdent, arities :: FnArityMap }
buildForeignDecls modName mbFfiInfo entries env0 =
  foldl step { env: env0, stmts: [], workers: [], arities: Map.empty } entries
  where
  step acc (Tuple ident mbTy) =
    let
      res = bridgeForeignExport ident mbTy mbFfiInfo
      qual = Qualified (Just modName) ident
      { env: env1, workers: w1, arities: a1 } = case res.pureArity of
        Just n ->
          { env: registerTopWorker ident (FnPureUncurried n) acc.env
          , workers: Array.snoc acc.workers (asUncurriedIdent ident)
          , arities: Map.insert qual (FnPureUncurried n) acc.arities
          }
        Nothing -> case res.effectArity of
          Just n ->
            { env: registerTopWorker ident (FnEffectDirect n) acc.env
            , workers: Array.snoc acc.workers (asEffectIdent ident)
            , arities: Map.insert qual (FnEffectDirect n) acc.arities
            }
          Nothing -> { env: acc.env, workers: acc.workers, arities: acc.arities }
    in
      { env: env1, stmts: acc.stmts <> res.stmts, workers: w1, arities: a1 }

codegenCtorClasses :: ProperName -> DataTypeMeta -> Array PyStmt
codegenCtorClasses _ _ = []

type TopGroupResult =
  { env :: CodegenEnv
  , stmts :: Array PyStmt
  , workers :: Array PyIdent
  , arities :: FnArityMap
  }

codegenTopLevelBindingGroup
  :: CodegenEnv -> BackendBindingGroup Ident NeutralExpr -> TopGroupResult
codegenTopLevelBindingGroup env@(CodegenEnv e) { bindings, recursive } =
  case recursive, NonEmptyArray.fromArray bindings of
    true, Just bindings' ->
      let
        tcoGroup = Tco.topLevelTcoEnvGroup e.currentModule bindings'
        bindings'' = map (Tco.analyze tcoGroup) <$> bindings'
        tcoRefBindings = Tco.topLevelTcoRefBindings e.currentModule bindings''
        isLoop = maybe false Tco.tcoRoleIsLoop tcoRefBindings
      in
        case toTcoBindings { isLoop, joins: [] } bindings'' of
          Just tco -> codegenTopTcoGroup env e.currentModule tco
          Nothing -> codegenTopRecNonTco env e.currentModule bindings bindings''
    _, _ ->
      foldl (codegenTopSingle e.currentModule)
        { env, stmts: [], workers: [], arities: Map.empty }
        bindings

codegenTopTcoGroup :: CodegenEnv -> ModuleName -> NonEmptyArray TcoBinding -> TopGroupResult
codegenTopTcoGroup env curMod tco =
  let
    tcoNames = map _.name tco
    tcoIdent = asTcoMutualIdent tcoNames
    tcoRefs = map (TcoTopLevel <<< Qualified (Just curMod)) tcoNames
    mode = mkTcoLoopMode tcoIdent tcoRefs tco pureMode
    env1 = foldr boundTopLevel env tcoNames
    tcoArr = NonEmptyArray.toArray tco
    envWorkers = foldl
      ( \acc b ->
          let
            n = NonEmptyArray.length b.arguments
          in
            if n >= 2 then registerTopWorker b.name (FnPureUncurried n) acc else acc
      )
      env1
      tcoArr
    newWorkers = Array.mapMaybe
      ( \b ->
          if NonEmptyArray.length b.arguments >= 2 then Just (asUncurriedIdent b.name) else Nothing
      )
      tcoArr
    newArities = foldl
      ( \m b ->
          let
            n = NonEmptyArray.length b.arguments
          in
            if n >= 2 then Map.insert (Qualified (Just curMod) b.name) (FnPureUncurried n) m else m
      )
      Map.empty
      tcoArr
    stmts = codegenTcoMutualLoop codegenBlockStatements true mode
      (boundTopLevel tcoIdent envWorkers)
      tcoIdent
      (NonEmptyArray.zip tcoNames tco)
  in
    { env: envWorkers, stmts, workers: newWorkers, arities: newArities }

codegenTopRecNonTco
  :: CodegenEnv
  -> ModuleName
  -> Array (Tuple Ident NeutralExpr)
  -> NonEmptyArray (Tuple Ident TcoExpr)
  -> TopGroupResult
codegenTopRecNonTco env curMod rawBindings bindings'' =
  let
    group = map (CodegenTopLevel <<< fst) rawBindings
    part = NonEmptyArray.partition (isLazyBinding curMod group) bindings''
    envLazy = foldr (lazyTopLevel <<< fst) env part.no
    classified = map
      ( \(Tuple id_ ex) ->
          { ident: id_, expr: ex, conv: classifyFn envLazy (Just (CodegenTopLevel id_)) ex }
      )
      part.yes
    envReg = foldl
      (\acc c -> maybe acc (\conv -> registerTopWorker c.ident conv acc) c.conv)
      envLazy
      classified
    strictAcc = foldl
      ( \acc c ->
          let
            r = emitTopClassified acc.env c.ident c.expr c.conv
          in
            { env: r.env, stmts: acc.stmts <> r.stmts }
      )
      { env: envReg, stmts: [] }
      classified
    strictStmts = strictAcc.stmts
    lazyStmts = part.no >>= \(Tuple id_ ex) -> emitTopLazy strictAcc.env id_ ex
    lazyInits = map
      ( \(Tuple id_ _) -> PyAssign (localVar (PyUserIdent id_))
          (PyCall (localVar (PySuffixedIdent id_ "lazy")) [])
      )
      part.no
    newWorkers = Array.mapMaybe (\c -> workerIdentFor c.ident <$> c.conv) classified
    newArities = foldl
      (\m c -> maybe m (\conv -> Map.insert (Qualified (Just curMod) c.ident) conv m) c.conv)
      Map.empty
      classified
    CodegenEnv strictBoundEnv = strictAcc.env
    CodegenEnv origEnv = env
    envBase = CodegenEnv origEnv { bound = strictBoundEnv.bound }
    envOut = foldl
      (\acc c -> maybe acc (\conv -> registerTopWorker c.ident conv acc) c.conv)
      envBase
      classified
  in
    { env: envOut
    , stmts: fold [ strictStmts, lazyStmts, lazyInits ]
    , workers: newWorkers
    , arities: newArities
    }

codegenTopSingle :: ModuleName -> TopGroupResult -> Tuple Ident NeutralExpr -> TopGroupResult
codegenTopSingle curMod acc (Tuple ident expr) =
  let
    tcoExpr = Tco.analyze [] expr
    conv = classifyFn acc.env Nothing tcoExpr
    r = emitTopClassified acc.env ident tcoExpr conv
    env' = maybe r.env (\c -> registerTopWorker ident c r.env) conv
    workers' = maybe acc.workers (\c -> Array.snoc acc.workers (workerIdentFor ident c)) conv
    arities' = maybe acc.arities (\c -> Map.insert (Qualified (Just curMod) ident) c acc.arities)
      conv
  in
    { env: env', stmts: acc.stmts <> r.stmts, workers: workers', arities: arities' }

dedupReExports :: Set Ident -> Array ReExport -> Array { mod :: ModuleName, ident :: Ident }
dedupReExports seen0 reExports =
  ( foldl
      ( \acc (ReExport reMod reIdent) ->
          if Set.member reIdent acc.seen then acc
          else
            { seen: Set.insert reIdent acc.seen
            , items: Array.snoc acc.items { mod: reMod, ident: reIdent }
            }
      )
      { seen: seen0, items: [] }
      reExports
  ).items

isPublic :: CodegenOptions -> Ident -> Boolean
isPublic opts id_ = not (Set.member id_ opts.privateNames)

isPublicPyIdent :: CodegenOptions -> PyIdent -> Boolean
isPublicPyIdent opts = case _ of
  PySuffixedIdent id_ _ -> isPublic opts id_
  PyUserIdent id_ -> isPublic opts id_
  _ -> true
