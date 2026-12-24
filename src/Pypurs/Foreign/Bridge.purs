-- | Synthesize Python FFI wrapper declarations from TAST ExprType and scanned `.py` metadata.
module Pypurs.Foreign.Bridge
  ( ForeignBridgePlan(..)
  , ForeignWrapperResult
  , bridgeForeignExport
  ) where

import Prelude

import Data.Array as Array
import Data.Map as Map
import Data.Maybe (Maybe(..))
import Data.String as String
import Data.String.Pattern (Pattern(..))
import Pypurs.Foreign.Scan (PyFfiFileInfo, PyFfiKind(..))
import Pypurs.PyAst (PyBinaryOp(..), PyExpr(..), PyIdent(..), PyStmt(..))
import Pypurs.PyAst.Names (isPythonReserved)
import Pypurs.RuntimeNames as RN
import PureScript.Backend.Optimizer.CoreFn (ExprType(..), Ident(..), Qualified(..))

data ForeignBridgePlan
  = BridgeRaw String
  | BridgeConst String
  | BridgePure String Int Boolean
  | BridgeEffect String Int Boolean
  | BridgeEffectFn String Int Boolean
  | BridgeFnN String Int
  | BridgeEffectFnAff String Int

type ForeignWrapperResult =
  { stmts :: Array PyStmt
  , pureArity :: Maybe Int
  , effectArity :: Maybe Int
  }

-- | Build the Python binding statements for one `foreign import` declaration.
bridgeForeignExport
  :: Ident -> Maybe ExprType -> Maybe PyFfiFileInfo -> ForeignWrapperResult
bridgeForeignExport ident mbTy mbInfo =
  let
    plan = planBridge ident mbTy mbInfo
  in
    emitBridgePlan ident plan

planBridge :: Ident -> Maybe ExprType -> Maybe PyFfiFileInfo -> ForeignBridgePlan
planBridge (Ident psName) mbTy mbInfo = case mbInfo of
  Nothing -> BridgeRaw psName
  Just info ->
    let
      mbExp = Map.lookup psName info.exports
      pyName = case mbExp of
        Just e -> e.pyName
        Nothing -> psName
    in
      if info.isRaw then BridgeRaw pyName
      else case mbExp of
        Nothing -> BridgeRaw pyName
        Just exp -> case exp.kind of
          PyFfiConst -> BridgeConst pyName
          PyFfiAsyncDef k -> BridgeEffectFnAff pyName k
          PyFfiDef k -> classifyDef pyName k mbTy

classifyDef :: String -> Int -> Maybe ExprType -> ForeignBridgePlan
classifyDef pyName pyArity = case _ of
  Nothing ->
    if pyArity <= 1 then BridgeRaw pyName
    else BridgePure pyName pyArity false
  Just rawTy ->
    let
      sig = peelType rawTy
    in
      case sig.ret of
        ADT name _ args
          | name == "Effect.Effect" || endsWith ".Effect" name ->
              BridgeEffect pyName (Array.length sig.args) (isUnitRet args)
          | name == "Effect.Aff.Compat.EffectFnAff" || endsWith ".EffectFnAff" name ->
              BridgeEffectFnAff pyName (Array.length sig.args)
          | Just n <- effectFnArity name ->
              BridgeEffectFn pyName n (isUnitLast args)
          | Just n <- pureFnArity name ->
              BridgeFnN pyName n
        _ ->
          let
            n = Array.length sig.args
            u = isUnitType sig.ret
          in
            if n == 0 && pyArity == 0 then BridgePure pyName 0 u
            else if n <= 1 && pyArity <= 1 then BridgePure pyName n u
            else BridgePure pyName (if n > 0 then n else pyArity) u

peelType :: ExprType -> { args :: Array ExprType, ret :: ExprType }
peelType = go []
  where
  go acc = case _ of
    ForAll _ inner -> go acc inner
    ConstrainedType cs inner ->
      let
        dictArgs = Array.replicate (Array.length cs) Any
      in
        go (acc <> dictArgs) inner
    Func args ret -> go (acc <> args) ret
    other -> { args: acc, ret: other }

isUnitType :: ExprType -> Boolean
isUnitType = case _ of
  Unit -> true
  ADT name _ [] -> name == "Data.Unit.Unit" || endsWith ".Unit" name
  _ -> false

isUnitRet :: Array ExprType -> Boolean
isUnitRet = case _ of
  [ t ] -> isUnitType t
  _ -> false

isUnitLast :: Array ExprType -> Boolean
isUnitLast arr = case Array.last arr of
  Just t -> isUnitType t
  Nothing -> false

effectFnArity :: String -> Maybe Int
effectFnArity name = case String.stripPrefix (Pattern "Effect.Uncurried.EffectFn") name of
  Just s -> parseSmallArity s
  Nothing -> Nothing

pureFnArity :: String -> Maybe Int
pureFnArity name = case String.stripPrefix (Pattern "Data.Function.Uncurried.Fn") name of
  Just s -> parseSmallArity s
  Nothing -> Nothing

parseSmallArity :: String -> Maybe Int
parseSmallArity = case _ of
  "1" -> Just 1
  "2" -> Just 2
  "3" -> Just 3
  "4" -> Just 4
  "5" -> Just 5
  "6" -> Just 6
  "7" -> Just 7
  "8" -> Just 8
  "9" -> Just 9
  "10" -> Just 10
  _ -> Nothing

endsWith :: String -> String -> Boolean
endsWith suffix s =
  let
    parts = String.split (Pattern suffix) s
  in
    Array.length parts >= 2 && Array.last parts == Just ""

emitBridgePlan :: Ident -> ForeignBridgePlan -> ForeignWrapperResult
emitBridgePlan ident = case _ of
  BridgeRaw pyName -> plainExport ident (ffiRef pyName)
  BridgeConst pyName -> plainExport ident (ffiRef pyName)
  BridgeFnN pyName _ -> plainExport ident (ffiRef pyName)
  BridgePure pyName n isUnit -> emitPureBridge ident pyName n isUnit
  BridgeEffect pyName n isUnit -> emitEffectBridge ident pyName n isUnit
  BridgeEffectFn pyName n isUnit -> emitEffectFnBridge ident pyName n isUnit
  BridgeEffectFnAff pyName n -> emitAffBridge ident pyName n

plainExport :: Ident -> PyExpr -> ForeignWrapperResult
plainExport ident expr =
  { stmts: [ assignUser ident expr ], pureArity: Nothing, effectArity: Nothing }

emitPureBridge :: Ident -> String -> Int -> Boolean -> ForeignWrapperResult
emitPureBridge ident pyName n isUnit
  | n == 0 =
      let
        call0 = PyCall (ffiRef pyName) []
      in
        plainExport ident (if isUnit then wrapUnit call0 else call0)
  | n == 1 =
      if isUnit then
        let
          p0 = PyGenIdent "_a0"
          call1 = wrapUnit (PyCall (ffiRef pyName) [ localVar p0 ])
        in
          { stmts:
              [ PyDef { name: PyUserIdent ident, params: [ p0 ], body: [ PyReturn (Just call1) ] } ]
          , pureArity: Nothing
          , effectArity: Nothing
          }
      else plainExport ident (ffiRef pyName)
  | otherwise =
      let
        params = mkParams n
        callN = PyCall (ffiRef pyName) (map localVar params)
        bodyExpr = if isUnit then wrapUnit callN else callN
        workerId = PySuffixedIdent ident "u"
        workerStmt =
          if isUnit then PyDef { name: workerId, params, body: [ PyReturn (Just bodyExpr) ] }
          else PyAssign (localVar workerId) (ffiRef pyName)
      in
        { stmts: [ workerStmt, assignUser ident (mkCurriedLambda params bodyExpr) ]
        , pureArity: Just n
        , effectArity: Nothing
        }

emitEffectBridge :: Ident -> String -> Int -> Boolean -> ForeignWrapperResult
emitEffectBridge ident pyName n isUnit =
  let
    params = mkParams n
    callN = PyCall (ffiRef pyName) (map localVar params)
    effBody =
      if isUnit then [ PyExprStmt callN, PyReturn (Just PyUnit) ]
      else [ PyReturn (Just callN) ]
    workerId = PySuffixedIdent ident "e"
    workerStmt = PyDef { name: workerId, params, body: effBody }
    curriedStmt =
      if n == 0 then PyDef { name: PyUserIdent ident, params: [], body: effBody }
      else
        assignUser ident
          (mkCurriedLambda params (PyLambda [] (PyCall (localVar workerId) (map localVar params))))
  in
    { stmts: [ workerStmt, curriedStmt ], pureArity: Nothing, effectArity: Just n }

emitEffectFnBridge :: Ident -> String -> Int -> Boolean -> ForeignWrapperResult
emitEffectFnBridge ident pyName n isUnit =
  let
    params = mkParams n
    callN = PyCall (ffiRef pyName) (map localVar params)
    body =
      if isUnit then [ PyExprStmt callN, PyReturn (Just PyUnit) ]
      else [ PyReturn (Just callN) ]
  in
    { stmts: [ PyDef { name: PyUserIdent ident, params, body } ]
    , pureArity: Nothing
    , effectArity: Nothing
    }

emitAffBridge :: Ident -> String -> Int -> ForeignWrapperResult
emitAffBridge ident pyName n =
  let
    params = mkParams n
    thunk = PyLambda [] (PyCall (ffiRef pyName) (map localVar params))
    affCall = PyRuntimeCall RN.affHelper [ thunk ]
  in
    plainExport ident (if n == 0 then affCall else mkCurriedLambda params affCall)

ffiRef :: String -> PyExpr
ffiRef pyName =
  if isPythonReserved pyName then
    PyCall (PyRaw "getattr") [ PyRaw RN.foreignImportAlias, PyStr pyName ]
  else
    PyAttr (PyRaw RN.foreignImportAlias) pyName

localVar :: PyIdent -> PyExpr
localVar id_ = PyVar (Qualified Nothing id_)

assignUser :: Ident -> PyExpr -> PyStmt
assignUser ident expr = PyAssign (localVar (PyUserIdent ident)) expr

wrapUnit :: PyExpr -> PyExpr
wrapUnit e = PyTernary (PyBinary PyIs e PyNone) PyUnit e

mkParams :: Int -> Array PyIdent
mkParams n =
  if n <= 0 then []
  else map (\i -> PyGenIdent ("_a" <> show i)) (Array.range 0 (n - 1))

mkCurriedLambda :: Array PyIdent -> PyExpr -> PyExpr
mkCurriedLambda params body =
  Array.foldr (\p acc -> PyLambda [ p ] acc) body params
