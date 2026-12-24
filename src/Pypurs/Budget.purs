-- | Centralized numeric safety valves and compiler budgets for pypurs.
module Pypurs.Budget
  ( defaultRewriteLimit
  , typeMemoCapacity
  , maxPassModuleBindings
  , maxPassScanNodes
  , maxInlineBodyNodes
  , maxSpecArity
  , maxWatchPollMs
  , maxNestingDepth
  ) where

defaultRewriteLimit :: Int
defaultRewriteLimit = 10000

typeMemoCapacity :: Int
typeMemoCapacity = 4096

maxPassModuleBindings :: Int
maxPassModuleBindings = 800

maxPassScanNodes :: Int
maxPassScanNodes = 4000

maxInlineBodyNodes :: Int
maxInlineBodyNodes = 40

maxSpecArity :: Int
maxSpecArity = 8

maxWatchPollMs :: Int
maxWatchPollMs = 150

-- | Maximum Python statement nesting depth before LambdaLift hoists nested `def`s
-- | to module top-level (CPython hard parser limit is MAXINDENT = 100).
maxNestingDepth :: Int
maxNestingDepth = 16
