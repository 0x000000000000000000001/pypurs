-- | Push single-use branch temporaries (including tuple-assigned TCO jumps)
-- | directly into branch assignments so `NestedState` sees direct updates.
module Pypurs.PyPass.TcoRecordOpt.NestedState.Alias
  ( pushBranchAliases
  ) where

import Prelude

import Data.Array as Array
import Data.Foldable (any)
import Data.Maybe (Maybe(..))
import Data.Set (Set)
import Data.Set as Set
import Data.Tuple (Tuple(..))
import Pypurs.PyAst (PyExpr(..), PyIdent, PyStmt(..), identToString)
import Pypurs.PyPass.Peephole.Compare (mentionsVarExpr, mentionsVarStmt)
import PureScript.Backend.Optimizer.CoreFn (Qualified(..))

pushBranchAliases :: Array PyIdent -> Array PyStmt -> Array PyStmt
pushBranchAliases params stmts0 =
  let
    paramSet = Set.fromFoldable (map identToString params)
    split = Array.concatMap (splitTargetSlot paramSet) stmts0
  in
    pushBlock 4 paramSet split

-- | Split `(a, b, ...) = (ea, eb, ...)` when a tracked parameter slot `p = br`
-- | can be separated cleanly (its `br` is not written by other slots and `p`
-- | is not read by other slots).
splitTargetSlot :: Set String -> PyStmt -> Array PyStmt
splitTargetSlot paramSet stmt = case stmt of
  PyAssign (PyTuple lhs) (PyTuple rhs) | Array.length lhs == Array.length rhs ->
    let
      pairs = Array.zip lhs rhs
    in
      case findSplittableSlot paramSet pairs of
        Just idx -> case Array.index pairs idx of
          Just (Tuple pExpr brExpr) ->
            let
              rest = fromMaybeArr (Array.deleteAt idx pairs) []
              restStmt = case rest of
                [] -> []
                [ Tuple l r ] -> [ PyAssign l r ]
                _ ->
                  [ PyAssign (PyTuple (map (\(Tuple l _) -> l) rest))
                      (PyTuple (map (\(Tuple _ r) -> r) rest))
                  ]
            in
              [ PyAssign pExpr brExpr ] <> restStmt
          Nothing -> [ stmt ]
        Nothing -> [ stmt ]
  _ -> [ stmt ]

findSplittableSlot :: Set String -> Array (Tuple PyExpr PyExpr) -> Maybe Int
findSplittableSlot paramSet pairs = go 0
  where
  len = Array.length pairs
  go i
    | i >= len = Nothing
    | otherwise = case Array.index pairs i of
        Just (Tuple (PyVar (Qualified Nothing pId)) rhs)
          | Set.member (identToString pId) paramSet && isSplitCandidate pId rhs ->
              let
                pKey = identToString pId
                others = fromMaybeArr (Array.deleteAt i pairs) []
                conflict = any (\(Tuple _ r) -> mentionsVarExpr pKey r) others
              in
                if not conflict then Just i else go (i + 1)
        _ -> go (i + 1)

isSplitCandidate :: PyIdent -> PyExpr -> Boolean
isSplitCandidate pId = case _ of
  PyVar (Qualified Nothing r) -> r /= pId
  PyTuple _ -> true
  PyDict _ -> true
  _ -> false

pushBlock :: Int -> Set String -> Array PyStmt -> Array PyStmt
pushBlock depth paramSet stmts0 =
  let
    descended = map descend stmts0
  in
    go depth descended
  where
  descend = case _ of
    PyIf c t f -> PyIf c (pushBlock depth Set.empty t) (pushBlock depth Set.empty f)
    other -> other
  go n stmts
    | n <= 0 = stmts
    | otherwise = case tryPushOne paramSet stmts of
        Just next -> go (n - 1) next
        Nothing -> stmts

tryPushOne :: Set String -> Array PyStmt -> Maybe (Array PyStmt)
tryPushOne paramSet stmts = scan (Array.length stmts - 1)
  where
  scan idx
    | idx < 1 = Nothing
    | otherwise = case Array.index stmts idx of
        Just (PyAssign (PyVar (Qualified Nothing pId)) (PyVar (Qualified Nothing brId)))
          | Set.isEmpty paramSet || Set.member (identToString pId) paramSet ->
              let
                pKey = identToString pId
                brKey = identToString brId
                after = Array.drop (idx + 1) stmts
              in
                case findBranchDef brKey (idx - 1) stmts of
                  Just ifIdx
                    | not (any (mentionsVarStmt brKey) after)
                    , not (any (mentionsVarStmt pKey) (Array.slice (ifIdx + 1) idx stmts))
                    , not (any (mentionsVarStmt brKey) (Array.slice (ifIdx + 1) idx stmts))
                    , not (any (mentionsVarStmt brKey) (Array.take ifIdx stmts)) ->
                        case Array.index stmts ifIdx of
                          Just ifStmt ->
                            let
                              rewritten = rewriteBranchTarget brKey pId ifStmt
                              mid = Array.slice (ifIdx + 1) idx stmts
                              before = Array.take ifIdx stmts
                            in
                              Just (before <> [ rewritten ] <> mid <> after)
                          Nothing -> scan (idx - 1)
                  _ -> scan (idx - 1)
        _ -> scan (idx - 1)

findBranchDef :: String -> Int -> Array PyStmt -> Maybe Int
findBranchDef brKey idx stmts
  | idx < 0 = Nothing
  | otherwise = case Array.index stmts idx of
      Just stmt@(PyIf _ _ _) | assignsVarOnlyAsTarget brKey stmt -> Just idx
      _ -> findBranchDef brKey (idx - 1) stmts

assignsVarOnlyAsTarget :: String -> PyStmt -> Boolean
assignsVarOnlyAsTarget key = case _ of
  PyIf c t f ->
    not (mentionsVarExpr key c) && branchAssigns key t && branchAssigns key f
  _ -> false

branchAssigns :: String -> Array PyStmt -> Boolean
branchAssigns key stmts = case Array.unsnoc stmts of
  Nothing -> false
  Just { init, last } ->
    not (any (mentionsVarStmt key) init) && case last of
      PyAssign (PyVar (Qualified Nothing v)) rhs ->
        identToString v == key && not (mentionsVarExpr key rhs)
      PyIf _ _ _ -> assignsVarOnlyAsTarget key last
      _ -> false

rewriteBranchTarget :: String -> PyIdent -> PyStmt -> PyStmt
rewriteBranchTarget brKey pId = case _ of
  PyIf c t f -> PyIf c (rewriteTail t) (rewriteTail f)
  other -> other
  where
  rewriteTail stmts = case Array.unsnoc stmts of
    Nothing -> stmts
    Just { init, last } -> case last of
      PyAssign (PyVar (Qualified Nothing v)) (PyVar (Qualified Nothing rhs))
        | identToString v == brKey && rhs == pId -> init
      PyAssign (PyVar (Qualified Nothing v)) rhs | identToString v == brKey ->
        Array.snoc init (PyAssign (PyVar (Qualified Nothing pId)) rhs)
      PyIf _ _ _ -> Array.snoc init (rewriteBranchTarget brKey pId last)
      _ -> stmts

fromMaybeArr :: forall a. Maybe a -> a -> a
fromMaybeArr (Just x) _ = x
fromMaybeArr Nothing d = d
