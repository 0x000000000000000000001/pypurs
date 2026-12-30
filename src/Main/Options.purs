-- | CLI option parsing, usage help, and version identity for pypurs.
module Main.Options
  ( EmissionMode(..)
  , Options
  , expandArgs
  , parseOptions
  , pypursVersion
  , usageText
  ) where

import Prelude

import Data.Array as Array
import Data.Either (Either(..))
import Data.Int as Int
import Data.Maybe (Maybe(..), isJust)
import Data.String as String
import Data.String.CodeUnits as SCU
import Data.String.Pattern (Pattern(..))
import Pypurs.Budget as Budget

pypursVersion :: String
pypursVersion = "1.2.0"

data EmissionMode
  = EmitModular
  | EmitModularAndBundle
  | EmitBundleOnly

derive instance Eq EmissionMode

type Options =
  { mainModule :: Maybe String
  , outputDir :: String
  , explicitOutputDir :: Boolean
  , ffiDirs :: Array String
  , devMode :: Boolean
  , releaseFlag :: Boolean
  , emission :: EmissionMode
  , watch :: Boolean
  , daemon :: Boolean
  , noDaemon :: Boolean
  , daemonSocket :: Maybe String
  , jobs :: Maybe Int
  , profileBuild :: Boolean
  , spagoMode :: Boolean
  , spagoTest :: Boolean
  , spagoPackage :: Maybe String
  , sources :: Array String
  , fromCoreFn :: Boolean
  , emitTcorefn :: Boolean
  , forceBuild :: Boolean
  , strictWarnings :: Boolean
  , censorCodes :: Array String
  , jsonErrors :: Boolean
  , rewriteLimit :: Int
  , noCache :: Boolean
  , verbose :: Boolean
  , quiet :: Boolean
  }

defaultOptions :: Options
defaultOptions =
  { mainModule: Nothing
  , outputDir: "output"
  , explicitOutputDir: false
  , ffiDirs: []
  , devMode: false
  , releaseFlag: false
  , emission: EmitModular
  , watch: false
  , daemon: false
  , noDaemon: false
  , daemonSocket: Nothing
  , jobs: Nothing
  , profileBuild: false
  , spagoMode: false
  , spagoTest: false
  , spagoPackage: Nothing
  , sources: []
  , fromCoreFn: false
  , emitTcorefn: false
  , forceBuild: false
  , strictWarnings: false
  , censorCodes: []
  , jsonErrors: false
  , rewriteLimit: Budget.defaultRewriteLimit
  , noCache: false
  , verbose: false
  , quiet: false
  }

-- | Split `--flag=value` into `[ "--flag", "value" ]`.
expandArgs :: Array String -> Array String
expandArgs = Array.concatMap expandOne
  where
  expandOne arg
    | SCU.take 2 arg == "--" = case String.indexOf (Pattern "=") arg of
        Just idx -> [ SCU.take idx arg, SCU.drop (idx + 1) arg ]
        Nothing -> [ arg ]
    | otherwise = [ arg ]

parseOptions :: Array String -> Either String Options
parseOptions args = do
  parsed <- parseLoop args 0 defaultOptions
  validateOptions parsed

validateOptions :: Options -> Either String Options
validateOptions parsed = do
  when (parsed.devMode && parsed.releaseFlag) $
    Left "--dev and --release are mutually exclusive"
  when (parsed.daemon && parsed.noDaemon) $
    Left "--daemon and --no-daemon are mutually exclusive"
  when (parsed.daemon && parsed.watch) $
    Left "--daemon and --watch are mutually exclusive"
  when (parsed.verbose && parsed.quiet) $
    Left "--verbose and --quiet are mutually exclusive"
  when (parsed.rewriteLimit <= 0) $
    Left "--rewrite-limit must be a positive integer"
  case parsed.jobs of
    Just j | j <= 0 || j > 64 -> Left "--jobs must be an integer between 1 and 64"
    _ -> pure unit
  pure parsed

parseLoop :: Array String -> Int -> Options -> Either String Options
parseLoop args i acc = case Array.index args i of
  Nothing -> Right acc
  Just flag -> parseFlag args i flag acc

parseFlag :: Array String -> Int -> String -> Options -> Either String Options
parseFlag args i flag acc = case flag of
  "--main" -> needVal args flag (i + 1) \v -> parseLoop args (i + 2) (acc { mainModule = Just v })
  "--output" -> needVal args flag (i + 1) \v ->
    parseLoop args (i + 2) (acc { outputDir = v, explicitOutputDir = true })
  "--ffi" -> needVal args flag (i + 1) \v ->
    parseLoop args (i + 2) (acc { ffiDirs = Array.snoc acc.ffiDirs v })
  "--dev" -> parseLoop args (i + 1) (acc { devMode = true })
  "--release" -> parseLoop args (i + 1) (acc { releaseFlag = true })
  "--bundle" -> parseLoop args (i + 1) (acc { emission = EmitModularAndBundle })
  "--bundle-only" -> parseLoop args (i + 1) (acc { emission = EmitBundleOnly })
  "--watch" -> parseLoop args (i + 1) (acc { watch = true })
  "--daemon" -> parseLoop args (i + 1) (acc { daemon = true })
  "--no-daemon" -> parseLoop args (i + 1) (acc { noDaemon = true })
  "--socket" -> needVal args flag (i + 1) \v ->
    parseLoop args (i + 2) (acc { daemonSocket = Just v })
  "--jobs" -> needVal args flag (i + 1) \v -> case Int.fromString v of
    Just n -> parseLoop args (i + 2) (acc { jobs = Just n })
    Nothing -> Left ("Invalid integer for --jobs: " <> v)
  "--profile-build" -> parseLoop args (i + 1) (acc { profileBuild = true })
  "--spago" -> parseLoop args (i + 1) (acc { spagoMode = true })
  "--spago-test" -> parseLoop args (i + 1) (acc { spagoMode = true, spagoTest = true })
  "--spago-package" -> needVal args flag (i + 1) \v ->
    parseLoop args (i + 2) (acc { spagoMode = true, spagoPackage = Just v })
  "--sources" -> needVal args flag (i + 1) \v ->
    parseLoop args (i + 2) (acc { sources = Array.snoc acc.sources v })
  "--from-corefn" -> parseLoop args (i + 1) (acc { fromCoreFn = true })
  "--emit-tcorefn" -> parseLoop args (i + 1) (acc { emitTcorefn = true })
  "--force" -> parseLoop args (i + 1) (acc { forceBuild = true })
  "--strict" -> parseLoop args (i + 1) (acc { strictWarnings = true })
  "--censor-codes" -> needVal args flag (i + 1) \v ->
    let
      codes = Array.filter (_ /= "") (map String.trim (String.split (Pattern ",") v))
    in
      parseLoop args (i + 2) (acc { censorCodes = acc.censorCodes <> codes })
  "--json-errors" -> parseLoop args (i + 1) (acc { jsonErrors = true })
  "--rewrite-limit" -> needVal args flag (i + 1) \v -> case Int.fromString v of
    Just n -> parseLoop args (i + 2) (acc { rewriteLimit = n })
    Nothing -> Left ("Invalid integer for --rewrite-limit: " <> v)
  "--no-cache" -> parseLoop args (i + 1) (acc { noCache = true })
  "--verbose" -> parseLoop args (i + 1) (acc { verbose = true })
  "-q" -> parseLoop args (i + 1) (acc { quiet = true })
  "--quiet" -> parseLoop args (i + 1) (acc { quiet = true })
  _
    | SCU.take 1 flag == "-" -> Left ("Unknown option: " <> flag)
    | otherwise -> parseLoop args (i + 1) (acc { sources = Array.snoc acc.sources flag })

needVal
  :: Array String -> String -> Int -> (String -> Either String Options) -> Either String Options
needVal args flag nextIdx k = case Array.index args nextIdx of
  Nothing -> Left ("Missing value for " <> flag)
  Just v | isJust (String.stripPrefix (Pattern "--") v) -> Left ("Missing value for " <> flag)
  Just v -> k v

usageText :: String
usageText = String.joinWith "\n"
  [ "pypurs " <> pypursVersion <> " - Autonomous PureScript-to-Python 3.12+ compiler"
  , ""
  , "Usage:"
  , "  pypurs [options]                           Compile PureScript to typed Python 3.12+"
  , "  pypurs init [dir] [--force]                Scaffold a zero-dependency starter project"
  , "  pypurs daemon <start|stop|status> [opts]   Manage the persistent build daemon"
  , "  pypurs --version                           Print version and exit"
  , "  pypurs --help                              Print this help message"
  , ""
  , "Options:"
  , "  --main <Module>         Entry module (reachability pruning and entrypoint emission)"
  , "  --output <dir>          Output directory (default: output)"
  , "  --bundle                Emit both modular Python files and single-file main.bundle.py"
  , "  --bundle-only           Emit only single-file output/<Main>/main.bundle.py"
  , "  --dev                   Fast development profile (skips heavy cross-module passes)"
  , "  --release               Optimized release profile (default)"
  , "  --watch                 Watch .purs and .py files and rebuild on changes (foreground)"
  , "  --daemon                Use the persistent build daemon (auto-starts; opt-in via PYPURS_DAEMON=1)"
  , "  --no-daemon             Force a local in-process build (overrides PYPURS_DAEMON=1)"
  , "  --socket <path>         Custom Unix socket path for --daemon / daemon commands"
  , "  --jobs <int>            Number of parallel compiler worker threads (default: P-cores)"
  , "  --profile-build         Emit JSON per-phase build profile timings on stderr"
  , "  --ffi <dir>             Additional directory searched for <Module>.py FFI files"
  , "  --spago                 Discover sources from spago.yaml / spago.lock via embedded mu"
  , "  --spago-test            Include test/**/*.purs and test dependencies"
  , "  --spago-package <name>  Select a single package in a multi-package Spago workspace"
  , "  --sources <glob>        Compile explicit .purs file(s) or globs (repeatable)"
  , "  --from-corefn           Read pre-generated TAST corefn.json files instead of running mu"
  , "  --emit-tcorefn          Also emit output/<Module>/corefn.json alongside in-memory IR"
  , "  --force                 Bypass .mu-cache and recompile all modules from scratch"
  , "  --strict                Fail on uncensored warnings"
  , "  --censor-codes <csv>    Silence comma-separated warning codes"
  , "  --json-errors           Emit PureScript-compatible JSON diagnostics"
  , "  --rewrite-limit <int>   PBO rewrite limit per binding (default: 10000)"
  , "  --no-cache              Disable incremental caches"
  , "  --verbose               Print detailed phase timings and module diagnostics"
  , "  -q, --quiet             Suppress progress timings on stderr"
  , "  -v, -V, --version       Print version"
  , "  -h, --help              Print help"
  ]
