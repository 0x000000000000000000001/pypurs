-- | Typed Python 3.12+ AST and dependency/runtime usage collector for pypurs.
module Pypurs.PyAst
  ( PyIdent(..)
  , PyUnaryOp(..)
  , PyBinaryOp(..)
  , PyExpr(..)
  , PyStmt(..)
  , PyReExport
  , PyModule
  , PyUsage
  , identToString
  , collectStmtsUsage
  ) where

import Prelude

import Data.Foldable (foldl)
import Data.Maybe (Maybe(..))
import Data.Set (Set)
import Data.Set as Set
import Data.Tuple (Tuple(..))
import Pypurs.PyAst.Names (escapeIdent, escapeIdentStr, mangleCtorClassName)
import PureScript.Backend.Optimizer.CoreFn (Ident, ModuleName, Qualified(..))

data PyIdent
  = PyUserIdent Ident
  | PyGenIdent String
  | PySuffixedIdent Ident String
  | PyCtorIdent Ident

derive instance Eq PyIdent
derive instance Ord PyIdent

identToString :: PyIdent -> String
identToString = case _ of
  PyUserIdent ident -> escapeIdent ident
  PyGenIdent name -> name
  PySuffixedIdent ident suffix -> escapeIdent ident <> "_" <> escapeIdentStr suffix
  PyCtorIdent ident -> mangleCtorClassName ident

data PyUnaryOp
  = PyNot
  | PyNeg
  | PyPos
  | PyBitNot

derive instance Eq PyUnaryOp

data PyBinaryOp
  = PyAdd
  | PySub
  | PyMul
  | PyDiv
  | PyFloorDiv
  | PyMod
  | PyEq
  | PyNeq
  | PyLt
  | PyLte
  | PyGt
  | PyGte
  | PyAnd
  | PyOr
  | PyBitAnd
  | PyBitOr
  | PyBitXor
  | PyShl
  | PyShr
  | PyIs
  | PyIsNot
  | PyIn
  | PyNotIn

derive instance Eq PyBinaryOp

data PyExpr
  = PyVar (Qualified PyIdent)
  | PyForeignVar Ident
  | PyInt Int
  | PyFloat Number
  | PyStr String
  | PyBool Boolean
  | PyNone
  | PyUnit
  | PyList (Array PyExpr)
  | PyTuple (Array PyExpr)
  | PyDict (Array (Tuple String PyExpr))
  | PyDictUpdate PyExpr (Array (Tuple String PyExpr))
  | PyAttr PyExpr String
  | PyIndex PyExpr PyExpr
  | PyCall PyExpr (Array PyExpr)
  | PyRuntimeCall String (Array PyExpr)
  | PyLambda (Array PyIdent) PyExpr
  | PyUnary PyUnaryOp PyExpr
  | PyBinary PyBinaryOp PyExpr PyExpr
  | PyTernary PyExpr PyExpr PyExpr
  | PyTypeIs PyExpr (Qualified PyIdent)
  | PyRaw String

data PyStmt
  = PyDef
      { name :: PyIdent
      , params :: Array PyIdent
      , body :: Array PyStmt
      }
  | PyClass
      { name :: PyIdent
      , slots :: Array String
      , tag :: Int
      }
  | PyAssign PyExpr PyExpr
  | PyReturn (Maybe PyExpr)
  | PyExprStmt PyExpr
  | PyIf PyExpr (Array PyStmt) (Array PyStmt)
  | PyWhile PyExpr (Array PyStmt)
  | PyForRange PyIdent PyExpr PyExpr (Array PyStmt)
  | PyForIn PyIdent PyExpr (Array PyStmt)
  | PyBreak
  | PyContinue
  | PyPass
  | PyRaise PyExpr
  | PyNonlocal (Array PyIdent)

type PyReExport =
  { mod :: ModuleName
  , ident :: Ident
  }

type PyModule =
  { name :: ModuleName
  , imports :: Array ModuleName
  , hasForeign :: Boolean
  , usesRuntime :: Boolean
  , runtimeHelpers :: Set String
  , ctors :: Array PyStmt
  , decls :: Array PyStmt
  , localExports :: Array PyIdent
  , foreignExports :: Array Ident
  , reExports :: Array PyReExport
  }

type PyUsage =
  { deps :: Set ModuleName
  , runtimeHelpers :: Set String
  }

emptyUsage :: PyUsage
emptyUsage = { deps: Set.empty, runtimeHelpers: Set.empty }

addDep :: ModuleName -> PyUsage -> PyUsage
addDep mn u = u { deps = Set.insert mn u.deps }

addHelper :: String -> PyUsage -> PyUsage
addHelper h u = u { runtimeHelpers = Set.insert h u.runtimeHelpers }

collectStmtsUsage :: Array PyStmt -> PyUsage
collectStmtsUsage = foldl collectStmt emptyUsage

collectStmt :: PyUsage -> PyStmt -> PyUsage
collectStmt u = case _ of
  PyDef d -> foldl collectStmt u d.body
  PyClass _ -> u
  PyAssign l r -> collectExpr (collectExpr u l) r
  PyReturn Nothing -> u
  PyReturn (Just e) -> collectExpr u e
  PyExprStmt e -> collectExpr u e
  PyIf c t f -> foldl collectStmt (foldl collectStmt (collectExpr u c) t) f
  PyWhile c b -> foldl collectStmt (collectExpr u c) b
  PyForRange _ lo hi b -> foldl collectStmt (collectExpr (collectExpr u lo) hi) b
  PyForIn _ iter b -> foldl collectStmt (collectExpr u iter) b
  PyBreak -> u
  PyContinue -> u
  PyPass -> u
  PyRaise e -> collectExpr u e
  PyNonlocal _ -> u

collectExpr :: PyUsage -> PyExpr -> PyUsage
collectExpr u = case _ of
  PyVar (Qualified (Just mn) _) -> addDep mn u
  PyVar _ -> u
  PyForeignVar _ -> u
  PyInt _ -> u
  PyFloat _ -> u
  PyStr _ -> u
  PyBool _ -> u
  PyNone -> u
  PyUnit -> addHelper "UNIT" u
  PyList xs -> foldl collectExpr u xs
  PyTuple xs -> foldl collectExpr u xs
  PyDict pairs -> foldl (\acc (Tuple _ e) -> collectExpr acc e) u pairs
  PyDictUpdate base pairs ->
    foldl (\acc (Tuple _ e) -> collectExpr acc e) (collectExpr u base) pairs
  PyAttr e _ -> collectExpr u e
  PyIndex e i -> collectExpr (collectExpr u e) i
  PyCall f args -> foldl collectExpr (collectExpr u f) args
  PyRuntimeCall helper args -> foldl collectExpr (addHelper helper u) args
  PyLambda _ body -> collectExpr u body
  PyUnary _ e -> collectExpr u e
  PyBinary _ a b -> collectExpr (collectExpr u a) b
  PyTernary c t f -> collectExpr (collectExpr (collectExpr u c) t) f
  PyTypeIs e (Qualified (Just mn) _) -> addDep mn (collectExpr u e)
  PyTypeIs e _ -> collectExpr u e
  PyRaw _ -> u
