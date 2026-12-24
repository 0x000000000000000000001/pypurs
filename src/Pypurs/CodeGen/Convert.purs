-- | Top-level PBO BackendModule to PyModule translator for pypurs.
module Pypurs.CodeGen.Convert
  ( codegenModule
  , module Env
  ) where

import Prelude

import Data.Array as Array
import Data.Array.NonEmpty (NonEmptyArray)
import Data.Array.NonEmpty as NonEmptyArray
import Data.Foldable (any, fold, foldl, foldr)
import Data.Map as Map
import Data.Maybe (Maybe(..), maybe)
import Data.Newtype (unwrap)
import Data.Set (Set)
import Data.Set as Set
import Data.Tuple (Tuple(..), fst, snd, uncurry)
import Pypurs.CodeGen.Convert.Env
  ( CodegenEnv(..)
  , CodegenOptions
  , CodegenRef(..)
  , CodegenRefType(..)
  , CodegenResult
  , CtorMetaMap
  , FnArityMap
  , FnConv(..)
  , TcoBinding
  , asEffectIdent
  , asTcoMutualIdent
  , asUncurriedIdent
  , boundTopLevel
  , effectMode
  , extractModuleCtors
  , freshNames
  , lazyTopLevel
  , localVar
  , pureMode
  , pushTcoScope
  , registerTopWorker
  , workerIdentFor
  )
import Pypurs.CodeGen.Convert.Env
  ( CtorMetaMap
  , FnArityMap
  , defaultCodegenOptions
  , extractModuleCtors
  ) as Env
import Pypurs.CodeGen.Convert.Expr (classifyFn, codegenBlockStatements, codegenExpr, isLazyBinding)
import Pypurs.CodeGen.Convert.Tco (codegenTcoMutualLoop, hasInnerTcoJoin, toTcoBindings)
import Pypurs.CodeGen.Normalize (normalizeGroup)
import Pypurs.Foreign.Bridge (bridgeForeignExport)
import Pypurs.Foreign.Scan (PyFfiFileInfo)
import Pypurs.PyAst (PyExpr(..), PyIdent(..), PyStmt(..), collectStmtsUsage)
import Pypurs.RuntimeNames as RN
import PureScript.Backend.Optimizer.Codegen.Tco (TcoExpr(..), TcoRef(..))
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
import PureScript.Backend.Optimizer.Semantics (CtorMeta, DataTypeMeta, NeutralExpr)
import PureScript.Backend.Optimizer.Syntax (BackendSyntax(..))

codegenModule
  :: CodegenOptions
  -> CtorMetaMap
  -> FnArityMap
  -> Maybe PyFfiFileInfo
  -> BackendModule
  -> CodegenResult
codegenModule options prevCtors prevArities mbFfiInfo modRaw =
  let
    mod = modRaw { bindings = map normalizeGroup modRaw.bindings }
    ctorMeta = Map.union (extractModuleCtors mod) prevCtors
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
      , globalConvs: prevArities
      , localConvs: Map.empty
      , names: Map.empty
      , options
      }
    dataTypes = Map.toUnfoldable mod.dataTypes :: Array (Tuple ProperName DataTypeMeta)
    ctors = Array.concatMap (uncurry codegenCtorClasses) dataTypes
    foreignBuilt = buildForeignDecls mod.name mbFfiInfo (Map.toUnfoldable mod.foreign) env0
    built = foldl stepTopGroup foreignBuilt mod.bindings
  in
    assembleModule options mod dataTypes foreignIdents ctors built

stepTopGroup :: TopGroupResult -> BackendBindingGroup Ident NeutralExpr -> TopGroupResult
stepTopGroup acc grp =
  let
    res = codegenTopLevelBindingGroup acc.env grp
  in
    { env: res.env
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
assembleModule options mod dataTypes foreignIdents ctors built =
  let
    usage = collectStmtsUsage (ctors <> built.stmts)
    localExportSet = Set.fromFoldable (map fst (mod.bindings >>= _.bindings))
    reExportsArr =
      dedupReExports (Set.union localExportSet foreignIdents) (Array.fromFoldable mod.reExports)
    reExportDeps = Set.fromFoldable (map _.mod reExportsArr)
    imports =
      Array.sort (Array.fromFoldable (Set.delete mod.name (Set.union usage.deps reExportDeps)))
    ctorClassIds = Array.concatMap
      (\(Tuple _ dm) -> map (PyCtorIdent <<< fst) (Map.toUnfoldable dm.constructors :: Array _))
      dataTypes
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
codegenCtorClasses _ dm =
  map mkOne (Map.toUnfoldable dm.constructors :: Array (Tuple Ident CtorMeta))
  where
  mkOne (Tuple ctorIdent meta) =
    let
      slots = Array.mapWithIndex (\i _ -> "_" <> show i) meta.fields
    in
      PyClass { name: PyCtorIdent ctorIdent, slots, tag: meta.tag }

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
    tcoRefs = Tuple tcoIdent (map (TcoTopLevel <<< Qualified (Just curMod)) tcoNames)
    isDirect = not (any (hasInnerTcoJoin (snd tcoRefs) <<< _.body) tco)
    mode = (pushTcoScope tcoRefs pureMode) { directTco = isDirect }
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
    classified = map (\(Tuple id_ ex) -> { ident: id_, expr: ex, conv: classifyFn ex }) part.yes
    envReg = foldl
      (\acc c -> maybe acc (\conv -> registerTopWorker c.ident conv acc) c.conv)
      envLazy
      classified
    strictStmts = classified >>= \c -> emitTopClassified envReg c.ident c.expr c.conv
    lazyStmts = part.no >>= \(Tuple id_ ex) -> emitTopLazy envReg id_ ex
    lazyInits = map
      ( \(Tuple id_ _) -> PyAssign (localVar (PyUserIdent id_))
          (PyCall (localVar (PyUserIdent id_)) [])
      )
      part.no
    newWorkers = Array.mapMaybe (\c -> workerIdentFor c.ident <$> c.conv) classified
    newArities = foldl
      (\m c -> maybe m (\conv -> Map.insert (Qualified (Just curMod) c.ident) conv m) c.conv)
      Map.empty
      classified
    envOut = foldl
      (\acc c -> maybe acc (\conv -> registerTopWorker c.ident conv acc) c.conv)
      env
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
    conv = classifyFn tcoExpr
    stmts' = emitTopClassified acc.env ident tcoExpr conv
    env' = maybe acc.env (\c -> registerTopWorker ident c acc.env) conv
    workers' = maybe acc.workers (\c -> Array.snoc acc.workers (workerIdentFor ident c)) conv
    arities' = maybe acc.arities (\c -> Map.insert (Qualified (Just curMod) ident) c acc.arities)
      conv
  in
    { env: env', stmts: acc.stmts <> stmts', workers: workers', arities: arities' }

emitTopClassified :: CodegenEnv -> Ident -> TcoExpr -> Maybe FnConv -> Array PyStmt
emitTopClassified env ident rawExpr conv =
  let
    tcoExpr = peelTyped rawExpr
  in
    case conv of
      Just (FnPureUncurried _) | TcoExpr _ (Abs args body) <- tcoExpr ->
        let
          res = freshNames RefStrict env args
          pyParams = map PyUserIdent (NonEmptyArray.toArray res.value)
          bodyStmts = codegenBlockStatements pureMode res.accum body
          workerId = asUncurriedIdent ident
          workerDef = PyDef { name: workerId, params: pyParams, body: ensureNonEmpty bodyStmts }
          curried = foldr (\p acc -> PyLambda [ p ] acc)
            (PyCall (localVar workerId) (map localVar pyParams))
            pyParams
        in
          [ workerDef, PyAssign (localVar (PyUserIdent ident)) curried ]
      Just (FnEffectDirect _) | TcoExpr _ (Abs args body) <- tcoExpr ->
        let
          res = freshNames RefStrict env args
          pyParams = map PyUserIdent (NonEmptyArray.toArray res.value)
          bodyStmts = codegenBlockStatements effectMode res.accum body
          workerId = asEffectIdent ident
          workerDef = PyDef { name: workerId, params: pyParams, body: ensureNonEmpty bodyStmts }
          thunk = PyLambda [] (PyCall (localVar workerId) (map localVar pyParams))
          curried = foldr (\p acc -> PyLambda [ p ] acc) thunk pyParams
        in
          [ workerDef, PyAssign (localVar (PyUserIdent ident)) curried ]
      _ -> case tcoExpr of
        TcoExpr _ (CtorDef _ _ tag []) ->
          [ PyAssign (localVar (PyUserIdent ident)) (PyCall (localVar (PyCtorIdent tag)) []) ]
        TcoExpr _ (Abs args body) | [ param ] <- NonEmptyArray.toArray args ->
          let
            res = freshNames RefStrict env [ param ]
            pyParams = map PyUserIdent res.value
            bodyStmts = codegenBlockStatements pureMode res.accum body
          in
            [ PyDef { name: PyUserIdent ident, params: pyParams, body: ensureNonEmpty bodyStmts } ]
        _ ->
          let
            r = codegenExpr env tcoExpr
          in
            r.stmts <> [ PyAssign (localVar (PyUserIdent ident)) r.expr ]

peelTyped :: TcoExpr -> TcoExpr
peelTyped = case _ of
  TcoExpr _ (Typed _ inner) -> peelTyped inner
  other -> other

emitTopLazy :: CodegenEnv -> Ident -> TcoExpr -> Array PyStmt
emitTopLazy env ident expr =
  let
    initId = PySuffixedIdent ident "init"
    body = codegenBlockStatements pureMode env expr
    initDef = PyDef { name: initId, params: [], body: ensureNonEmpty body }
    bindCall = PyRuntimeCall RN.bindingHelper [ PyStr (unwrap ident), localVar initId ]
  in
    [ initDef, PyAssign (localVar (PyUserIdent ident)) bindCall ]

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

ensureNonEmpty :: Array PyStmt -> Array PyStmt
ensureNonEmpty stmts = if Array.null stmts then [ PyPass ] else stmts
