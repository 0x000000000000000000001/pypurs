-- | Centralized numeric safety valves and compiler budgets for pypurs.
module Pypurs.Budget
  ( boundedDepth
  , boundedWidth
  , caseOfCaseMaxArms
  , caseOfCaseMaxNodes
  , compositionNodes
  , defaultRewriteLimit
  , endoChainMaxSteps
  , endoMaxArity
  , genericMaxDepth
  , groupBindings
  , inlineBody
  , inlineLimit
  , inputNodes
  , int32MaxFloat
  , letRecLiftMaxParams
  , maxInlineBodyNodes
  , maxNestingDepth
  , maxPassModuleBindings
  , maxPassScanNodes
  , maxSpecArity
  , maxWatchPollMs
  , moduleBindings
  , proofNodes
  , scanNodes
  , simplifyDepth
  , simplifyMaxRounds
  , smallInlineMaxNodes
  , smallInlineMaxUses
  , stateFuel
  , successorNodes
  , typeMemoCapacity
  , workerLimit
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

moduleBindings :: Int
moduleBindings = 256

groupBindings :: Int
groupBindings = 64

scanNodes :: Int
scanNodes = 32768

stateFuel :: Int
stateFuel = 65536

workerLimit :: Int
workerLimit = 32

inlineLimit :: Int
inlineLimit = 256

proofNodes :: Int
proofNodes = 1024

inputNodes :: Int
inputNodes = 128

successorNodes :: Int
successorNodes = 512

compositionNodes :: Int
compositionNodes = 512

inlineBody :: Int
inlineBody = 4096

boundedDepth :: Int
boundedDepth = 256

boundedWidth :: Int
boundedWidth = 64

int32MaxFloat :: Number
int32MaxFloat = 2147483647.0

genericMaxDepth :: Int
genericMaxDepth = 64

endoMaxArity :: Int
endoMaxArity = 32

endoChainMaxSteps :: Int
endoChainMaxSteps = 16

letRecLiftMaxParams :: Int
letRecLiftMaxParams = 16

simplifyDepth :: Int
simplifyDepth = 64

simplifyMaxRounds :: Int
simplifyMaxRounds = 3

caseOfCaseMaxArms :: Int
caseOfCaseMaxArms = 3

caseOfCaseMaxNodes :: Int
caseOfCaseMaxNodes = 40

smallInlineMaxUses :: Int
smallInlineMaxUses = 6

smallInlineMaxNodes :: Int
smallInlineMaxNodes = 96
