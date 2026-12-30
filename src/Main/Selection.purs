-- | Select target main modules and prune CoreFn modules to their reachable
-- | PureScript-import + Python-FFI closure.
module Main.Selection
  ( selectTargetMains
  , selectModules
  , expandFfiReachable
  ) where

import Prelude

import Data.Array as Array
import Data.Either (Either(..))
import Data.Enum as Enum
import Data.Foldable (foldl)
import Data.List (List(..))
import Data.List as List
import Data.Map (Map)
import Data.Map as Map
import Data.Maybe (Maybe(..), fromMaybe)
import Data.Newtype (unwrap)
import Data.Set (Set)
import Data.Set as Set
import Data.String as String
import Data.String.Pattern (Pattern(..))
import Data.Tuple (Tuple)
import Effect (Effect)
import Pypurs.Analysis.PurlogDemand.FfiScan as FfiScan
import Pypurs.Foreign.PyFiles as PyFiles
import PureScript.Backend.Optimizer.CoreFn (Ann, Ident(..), Module(..), ModuleName, importName)

type ModuleGraphNode =
  { name :: String
  , path :: String
  , deps :: Array String
  }

selectTargetMains :: Maybe String -> Array (Module Ann) -> Either String (Array String)
selectTargetMains mbMain modules = case mbMain of
  Just mainMod ->
    case Array.find (\(Module m) -> unwrap m.name == mainMod) modules of
      Nothing -> Left ("Entry module not found: " <> mainMod)
      Just (Module m) ->
        if Array.elem (Ident "main") m.exports then Right [ mainMod ]
        else Left ("Entry module " <> mainMod <> " does not export `main`")
  Nothing ->
    Right $ Array.mapMaybe
      (\(Module m) -> if Array.elem (Ident "main") m.exports then Just (unwrap m.name) else Nothing)
      modules

selectModules
  :: Array String
  -> Map ModuleName String
  -> List (Module Ann)
  -> List (Module Ann)
selectModules targetMains foreignMap modules
  | Array.null targetMains = modules
  | otherwise =
      let
        psDepMap = foldl
          ( \acc (Module m) -> Map.insert (unwrap m.name) (map (unwrap <<< importName) m.imports)
              acc
          )
          Map.empty
          modules
        knownMods = Array.fromFoldable (Map.keys psDepMap)
        depMap = addFfiEdges psDepMap (FfiScan.scanPyFfiEdges knownMods foreignMap)
        keep = reachableFrom Set.empty depMap targetMains
      in
        List.filter (\(Module m) -> Set.member (unwrap m.name) keep) modules

-- | Expand a PureScript-import-reachable module set with modules referenced
-- | transitively via Python FFI (`m_<Mod>`, `f_<Mod>`, and `sys.modules["..."]`).
-- | `allPaths` provides all discovered workspace `.purs` paths so cold-pruned
-- | `mu` waves can still surface unread FFI target modules via `foreignMissing`.
expandFfiReachable
  :: Array String
  -> Array String
  -> Array ModuleGraphNode
  -> Set String
  -> Effect (Set String)
expandFfiReachable ffiDirs allPaths graph baseKeep
  | Array.length graph >= Array.length allPaths
      && Array.all (\n -> Set.member n.name baseKeep) graph = pure baseKeep
  | otherwise =
      let
        depMap = foldl (\acc n -> Map.insert n.name n.deps acc) Map.empty graph
        nodeMap = foldl (\acc n -> Map.insert n.name n acc) Map.empty graph
        candidateMods = Set.union (Set.fromFoldable (map _.name graph))
          (candidateModsFromPaths allPaths)
        modByMangled = FfiScan.buildMangledModMap (Array.fromFoldable candidateMods)
        ctx = { ffiDirs, allPaths, graph, depMap, nodeMap, modByMangled }
        initialFrontier = Array.filter (\nm -> Map.member nm nodeMap) (Array.fromFoldable baseKeep)
      in
        expandFfiLoop ctx false Map.empty baseKeep initialFrontier

type ExpandCtx =
  { ffiDirs :: Array String
  , allPaths :: Array String
  , graph :: Array ModuleGraphNode
  , depMap :: Map String (Array String)
  , nodeMap :: Map String ModuleGraphNode
  , modByMangled :: Map String String
  }

expandFfiLoop
  :: ExpandCtx
  -> Boolean
  -> Map ModuleName String
  -> Set String
  -> Array String
  -> Effect (Set String)
expandFfiLoop ctx scannedSys knownFfi kept frontier
  | Array.null frontier = pure kept
  | otherwise = do
      let frontierNodes = Array.mapMaybe (\nm -> Map.lookup nm ctx.nodeMap) frontier
      frontierFfi <- PyFiles.resolveForeignPyPaths ctx.ffiDirs frontierNodes
      let
        allFfi0 = Map.union frontierFfi knownFfi
        mangledTargets = collectMangledTargets ctx.modByMangled frontierFfi
      sysRes <- resolveSysProviders ctx scannedSys kept frontierFfi allFfi0
      if sysRes.needFullFallback then pure Set.empty
      else do
        let
          newSeeds = Array.filter
            (\t -> not (Set.member t kept))
            (mangledTargets <> sysRes.sysTargets)
        if Array.null newSeeds then pure kept
        else
          let
            inGraph = Array.filter (\t -> Map.member t ctx.depMap) newSeeds
            unread = Array.filter (\t -> not (Map.member t ctx.depMap)) newSeeds
            keptInGraph = reachableFrom kept ctx.depMap inGraph
            kept' = foldl (flip Set.insert) keptInGraph unread
            nextFrontier = Array.filter
              (\n -> Map.member n ctx.nodeMap && not (Set.member n kept))
              (Array.fromFoldable keptInGraph)
          in
            expandFfiLoop ctx sysRes.scannedSys' sysRes.allFfi kept' nextFrontier

resolveSysProviders
  :: ExpandCtx
  -> Boolean
  -> Set String
  -> Map ModuleName String
  -> Map ModuleName String
  -> Effect
       { allFfi :: Map ModuleName String
       , scannedSys' :: Boolean
       , sysTargets :: Array String
       , needFullFallback :: Boolean
       }
resolveSysProviders ctx scannedSys kept frontierFfi allFfi0 = do
  let mentionsSys = hasExternalSysModKey frontierFfi
  if not mentionsSys && not scannedSys then
    pure { allFfi: allFfi0, scannedSys': false, sysTargets: [], needFullFallback: false }
  else if mentionsSys && not scannedSys && Array.length ctx.graph < Array.length ctx.allPaths then
    do
      let
        loadedPaths = Set.fromFoldable (map _.path ctx.graph)
        unreadNodes = Array.mapMaybe
          ( \p ->
              if Set.member p loadedPaths then Nothing
              else Just { name: p, path: p }
          )
          ctx.allPaths
      unreadFfi <- PyFiles.resolveForeignPyPaths ctx.ffiDirs unreadNodes
      let
        hasUnreadProvider = Array.any
          (String.contains (Pattern "sys.modules["))
          (Array.fromFoldable (Map.values unreadFfi))
      if hasUnreadProvider then
        pure { allFfi: allFfi0, scannedSys': true, sysTargets: [], needFullFallback: true }
      else do
        let unscanned = Array.filter (\n -> not (Set.member n.name kept)) ctx.graph
        restFfi <- PyFiles.resolveForeignPyPaths ctx.ffiDirs unscanned
        let allFfi = Map.union allFfi0 restFfi
        pure
          { allFfi
          , scannedSys': true
          , sysTargets: collectSysTargets kept allFfi
          , needFullFallback: false
          }
  else if mentionsSys && not scannedSys then do
    let unscanned = Array.filter (\n -> not (Set.member n.name kept)) ctx.graph
    restFfi <- PyFiles.resolveForeignPyPaths ctx.ffiDirs unscanned
    let allFfi = Map.union allFfi0 restFfi
    pure
      { allFfi
      , scannedSys': true
      , sysTargets: collectSysTargets kept allFfi
      , needFullFallback: false
      }
  else
    pure
      { allFfi: allFfi0
      , scannedSys': scannedSys
      , sysTargets: collectSysTargets kept allFfi0
      , needFullFallback: false
      }

hasExternalSysModKey :: Map ModuleName String -> Boolean
hasExternalSysModKey ffiMap =
  Array.any
    (\src -> not (Set.isEmpty (Set.delete "__main__" (FfiScan.scanSysModKeys src))))
    (Array.fromFoldable (Map.values ffiMap))

candidateModsFromPaths :: Array String -> Set String
candidateModsFromPaths = foldl addPathCandidates Set.empty
  where
  addPathCandidates acc rawPath =
    let
      norm = String.replaceAll (Pattern "\\") (String.Replacement "/") rawPath
    in
      case String.stripSuffix (Pattern ".purs") norm of
        Nothing -> acc
        Just stem ->
          let
            segs = String.split (Pattern "/") stem
          in
            walkSuffixes (Array.length segs - 1) "" segs acc

  walkSuffixes idx suffix segs acc
    | idx < 0 = acc
    | otherwise = case Array.index segs idx of
        Nothing -> acc
        Just seg | isModSegment seg ->
          let
            next = if suffix == "" then seg else seg <> "." <> suffix
          in
            walkSuffixes (idx - 1) next segs (Set.insert next acc)
        _ -> acc

  isModSegment s = case String.codePointAt 0 s of
    Just cp ->
      let
        c = Enum.fromEnum cp
      in
        c >= 65 && c <= 90
    Nothing -> false

collectMangledTargets :: Map String String -> Map ModuleName String -> Array String
collectMangledTargets modByMangled ffiMap =
  Array.concatMap
    (\src -> if String.null src then [] else FfiScan.scanMangledTokens modByMangled src)
    (Array.fromFoldable (Map.values ffiMap))

collectSysTargets :: Set String -> Map ModuleName String -> Array String
collectSysTargets kept allFfi =
  let
    entries = Map.toUnfoldable allFfi :: Array (Tuple ModuleName String)
    edges = FfiScan.collectSysModulesEdges entries
  in
    Array.mapMaybe (\e -> if Set.member e.fromMod kept then Just e.toMod else Nothing) edges

addFfiEdges
  :: Map String (Array String)
  -> Array { fromMod :: String, toMod :: String }
  -> Map String (Array String)
addFfiEdges = foldl \acc edge ->
  if edge.fromMod == edge.toMod then acc
  else Map.alter (Just <<< flip Array.snoc edge.toMod <<< fromMaybe []) edge.fromMod acc

reachableFrom :: Set String -> Map String (Array String) -> Array String -> Set String
reachableFrom initial depMap roots = go initial (List.fromFoldable roots)
  where
  go visited = case _ of
    Nil -> visited
    Cons cur rest ->
      if Set.member cur visited then go visited rest
      else
        let
          visited' = Set.insert cur visited
          deps = fromMaybe [] (Map.lookup cur depMap)
          next = foldl (\q d -> if Set.member d visited' then q else Cons d q) rest deps
        in
          go visited' next
