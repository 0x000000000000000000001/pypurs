// Multi-type optimization and IEEE-754 differential test matrix.
// Verifies BOTH generated Python code properties (passes triggered, no fallback
// curried/boxed calls, semantic guardrails respected) AND exact runtime parity
// against official `purs` JS across Python 3.12+, modular, bundle, and --dev.
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test, { after, before } from 'node:test';
import { fileURLToPath } from 'node:url';
import {
  buildWorkspaceExtraPackagesYaml,
  detectPythons,
  ensureSpagoEnv,
  runSpagoFetch,
} from '../../tools/test/spago-helper.mjs';

const root = fileURLToPath(new URL('../..', import.meta.url));
const jsBin = path.join(root, 'bin', 'pypurs.js');
const pythons = detectPythons().map((p) => p.bin);

function findOfficialPurs() {
  const candidates = ['/opt/homebrew/bin/purs', path.join(root, 'node_modules/.bin/purs')];
  for (const bin of candidates) {
    if (fs.existsSync(bin)) return bin;
  }
  return 'purs';
}

const officialPurs = findOfficialPurs();

const MATRIX_DEPS = [
  'arrays',
  'console',
  'const',
  'effect',
  'enums',
  'foldable-traversable',
  'functions',
  'identity',
  'integers',
  'maybe',
  'newtype',
  'numbers',
  'partial',
  'prelude',
  'st',
  'strings',
  'tailrec',
  'tuples',
];

function sliceFn(code, fnName) {
  const re = new RegExp(`^def ${fnName}\\(`, 'm');
  const m = re.exec(code);
  assert.ok(m, `Expected generated function def ${fnName}(...)`);
  const start = m.index;
  const afterHeader = code.indexOf('\n', start);
  const rest = afterHeader === -1 ? '' : code.slice(afterHeader + 1);
  const nextTop = rest.search(/^(?:def |class |[A-Za-z_]\w*\s*=)/m);
  return nextTop === -1 ? code.slice(start) : code.slice(start, afterHeader + 1 + nextTop);
}

let sharedDir = null;

before(() => {
  sharedDir = fs.mkdtempSync(path.join(os.tmpdir(), 'pypurs-matrix-'));
  fs.mkdirSync(path.join(sharedDir, 'src'), { recursive: true });
  const depsYaml = MATRIX_DEPS.map((d) => `    - ${d}`).join('\n');
  const extraYaml = buildWorkspaceExtraPackagesYaml();
  fs.writeFileSync(
    path.join(sharedDir, 'spago.yaml'),
    `package:
  name: multitype-matrix
  dependencies:
${depsYaml}
workspace:
  packageSet:
    registry: 77.10.1
  extraPackages:
${extraYaml}
`,
  );
  runSpagoFetch(sharedDir, root);
});

after(() => {
  if (sharedDir) {
    fs.rmSync(sharedDir, { recursive: true, force: true });
    sharedDir = null;
  }
});

function runDifferentialMatrix(name, { pursSource, pyFfi, jsFfi, assertCodegen }) {
  const dir = sharedDir;
  fs.writeFileSync(path.join(dir, 'src', 'Main.purs'), pursSource);
  fs.writeFileSync(path.join(dir, 'src', 'Main.py'), pyFfi);
  fs.writeFileSync(path.join(dir, 'src', 'Main.js'), jsFfi);

  for (const stale of [
    'output/Main',
    'output/_ps/m_Main.py',
    'output/_ps/f_Main.py',
    'output-dev/Main',
    'output-dev/_ps/m_Main.py',
    'output-dev/_ps/f_Main.py',
    'output-js/Main',
  ]) {
    fs.rmSync(path.join(dir, stale), { recursive: true, force: true });
  }

  // 1. Compile with pypurs (Release modular + bundle, and --dev modular).
  execFileSync('node', ['--stack-size=4096', jsBin, '--main', 'Main', '--bundle', '--quiet'], {
    cwd: dir,
    env: ensureSpagoEnv(root),
    stdio: 'pipe',
  });
  execFileSync(
    'node',
    ['--stack-size=4096', jsBin, '--main', 'Main', '--dev', '--output', 'output-dev', '--quiet'],
    {
      cwd: dir,
      env: ensureSpagoEnv(root),
      stdio: 'pipe',
    },
  );

  const genRelease = fs.readFileSync(path.join(dir, 'output', '_ps', 'm_Main.py'), 'utf8');
  const genDev = fs.readFileSync(path.join(dir, 'output-dev', '_ps', 'm_Main.py'), 'utf8');

  // 2. Compile and run official `purs` JS oracle via Spago + Node.
  const spagoBin = path.join(root, 'node_modules/.bin/spago');
  const pursDir = path.dirname(officialPurs);
  const jsEnv = {
    ...ensureSpagoEnv(root),
    PATH: `${pursDir}:${path.join(root, 'node_modules/.bin')}:${process.env.PATH || ''}`,
  };
  execFileSync(spagoBin, ['build', '--output', 'output-js'], {
    cwd: dir,
    env: jsEnv,
    stdio: 'pipe',
  });
  const jsOut = execFileSync(
    process.execPath,
    [
      '-e',
      `import(${JSON.stringify(path.join(dir, 'output-js/Main/index.js'))}).then(m => m.main())`,
    ],
    { cwd: dir, encoding: 'utf8' },
  ).trim();

  // 3. Assert generated Python code properties.
  if (assertCodegen) {
    assertCodegen(genRelease, genDev);
  }

  // 4. Assert exact runtime parity across every detected Python 3.12+ runtime and mode.
  for (const py of pythons) {
    const modOut = execFileSync(py, ['output/Main/main.py'], {
      cwd: dir,
      encoding: 'utf8',
    }).trim();
    assert.equal(modOut, jsOut, `[${name}] Release modular vs official purs JS mismatch on ${py}`);

    const bunOut = execFileSync(py, ['output/Main/main.bundle.py'], {
      cwd: dir,
      encoding: 'utf8',
    }).trim();
    assert.equal(bunOut, jsOut, `[${name}] Release bundle vs official purs JS mismatch on ${py}`);

    const devOut = execFileSync(py, ['output-dev/Main/main.py'], {
      cwd: dir,
      encoding: 'utf8',
    }).trim();
    assert.equal(devOut, jsOut, `[${name}] --dev modular vs official purs JS mismatch on ${py}`);
  }
}

test('Matrix 1: multi-type passes (ThunkFusion, CountedEndoFusion, ArrayLoops, Traversable, GenericDeforest, ClosedRegion)', () => {
  runDifferentialMatrix('passes', {
    pursSource: `module Main where

import Prelude
import Data.Array as Array
import Data.Const (Const(..))
import Data.Eq.Generic (genericEq)
import Data.Foldable (foldl, foldr)
import Data.Generic.Rep (class Generic)
import Data.Identity (Identity(..))
import Data.Maybe (Maybe(..))
import Data.Monoid.Additive (Additive(..))
import Data.Monoid.Conj (Conj(..))
import Data.Monoid.Multiplicative (Multiplicative(..))
import Data.Newtype (class Newtype, unwrap)
import Data.Ord.Generic (genericCompare)
import Data.Show.Generic (genericShow)
import Data.Traversable (traverse)
import Effect (Effect)
import Effect.Console (log)

foreign import opaque :: forall a. a -> a
foreign import mkNaN :: Unit -> Number

-- 1. ThunkFusion across Int, Number, String (LHS & RHS), Boolean
thunkInt :: Int -> (Unit -> Int) -> (Unit -> Int)
thunkInt n th = if n == 0 then th else thunkInt (n - 1) (\\_ -> th unit + 3)

thunkNum :: Int -> (Unit -> Number) -> (Unit -> Number)
thunkNum n th = if n == 0 then th else thunkNum (n - 1) (\\_ -> th unit + 0.25)

thunkStrR :: Int -> (Unit -> String) -> (Unit -> String)
thunkStrR n th = if n == 0 then th else thunkStrR (n - 1) (\\_ -> th unit <> "a")

thunkStrL :: Int -> (Unit -> String) -> (Unit -> String)
thunkStrL n th = if n == 0 then th else thunkStrL (n - 1) (\\_ -> "p" <> th unit)

thunkBool :: Int -> (Unit -> Boolean) -> (Unit -> Boolean)
thunkBool n th = if n == 0 then th else thunkBool (n - 1) (\\_ -> not (th unit))

runThunks :: Int -> String
runThunks n =
  show (thunkInt n (\\_ -> 10) unit) <> "|"
    <> show (thunkNum n (\\_ -> 1.0) unit) <> "|"
    <> thunkStrR n (\\_ -> "s:") unit <> "|"
    <> thunkStrL n (\\_ -> ":e") unit <> "|"
    <> show (thunkBool n (\\_ -> false) unit)

-- 2. CountedEndoFusion across Int, Number, String, Boolean
churchInt :: Int -> (Int -> Int) -> Int -> Int
churchInt n =
  if n == 0 then \\_ x -> x
  else let prev = churchInt (n - 1) in \\f x -> f (prev f x)

churchNum :: Int -> (Number -> Number) -> Number -> Number
churchNum n =
  if n == 0 then \\_ x -> x
  else let prev = churchNum (n - 1) in \\f x -> f (prev f x)

churchStr :: Int -> (String -> String) -> String -> String
churchStr n =
  if n == 0 then \\_ x -> x
  else let prev = churchStr (n - 1) in \\f x -> f (prev f x)

churchBool :: Int -> (Boolean -> Boolean) -> Boolean -> Boolean
churchBool n =
  if n == 0 then \\_ x -> x
  else let prev = churchBool (n - 1) in \\f x -> f (prev f x)

-- Polymorphic and composed CountedEndoFusion producers
churchPoly :: forall a. Int -> (a -> a) -> a -> a
churchPoly n =
  if n == 0 then \\_ x -> x
  else let prev = churchPoly (n - 1) in \\f x -> f (prev f x)

churchSqPoly :: forall a. Int -> (a -> a) -> a -> a
churchSqPoly n =
  let c = churchPoly n
  in \\f x -> c (c f) x

runEndos :: Int -> String
runEndos n =
  show (churchInt n (\\x -> x + 2) 5) <> "|"
    <> show (churchNum n (\\x -> x + 0.5) 1.0) <> "|"
    <> churchStr n (\\x -> x <> "b") "e:" <> "|"
    <> show (churchBool n (\\x -> not x) true) <> "|"
    <> show (churchPoly n (\\x -> x + 3) 1) <> "|"
    <> show (churchPoly n (\\x -> x + 0.25) 2.0) <> "|"
    <> churchPoly n (\\x -> x <> "p") "q:" <> "|"
    <> show (churchPoly n (\\x -> not x) false) <> "|"
    <> show (churchSqPoly n (\\x -> x + 1) 0) <> "|"
    <> show (churchSqPoly n (\\x -> x + 0.5) 1.0) <> "|"
    <> churchSqPoly n (\\x -> x <> "s") "r:" <> "|"
    <> show (churchSqPoly n (\\x -> not x) true)

-- 3. ArrayLoops: foldl, foldr, zipWith across Int, Number, String, Boolean
sumInts :: Array Int -> Int
sumInts xs = foldl (+) 0 xs

sumNums :: Array Number -> Number
sumNums xs = foldl (+) 0.0 xs

subNumsRight :: Array Number -> Number
subNumsRight xs = foldr (-) 0.0 xs

joinStrs :: Array String -> String
joinStrs xs = foldl (<>) "" xs

allBools :: Array Boolean -> Boolean
allBools xs = foldl (&&) true xs

zipMulNums :: Array Number -> Array Number -> Array Number
zipMulNums xs ys = Array.zipWith (*) xs ys

-- 4. Traversable: Identity, Maybe, Const (associative vs non-associative!)
travIdNum :: Array Number -> Array Number
travIdNum xs = unwrap (traverse (\\x -> Identity (x * 2.0)) xs)

travMaybeStr :: Array String -> Maybe (Array String)
travMaybeStr xs = traverse (\\s -> if s == "bad" then Nothing else Just (s <> "!")) xs

travConstInt :: Array Int -> Int
travConstInt xs = unwrap (unwrap (traverse (\\x -> Const (Additive x)) xs))

travConstStr :: Array String -> String
travConstStr xs = unwrap (traverse (\\s -> Const s) xs)

travConstConj :: Array Boolean -> Boolean
travConstConj xs = unwrap (unwrap (traverse (\\b -> Const (Conj b)) xs))

-- Non-associative Const monoids: MUST preserve balanced-tree traverseArrayImpl!
travConstNum :: Array Number -> Number
travConstNum xs = unwrap (unwrap (traverse (\\x -> Const (Additive x)) xs))

travConstMulInt :: Array Int -> Int
travConstMulInt xs = unwrap (unwrap (traverse (\\x -> Const (Multiplicative x)) xs))

-- 5. GenericDeforest across multi-ctor ADT with Int, Number, String, Boolean, Record, newtype
newtype Tag = Tag String
derive instance Newtype Tag _
derive newtype instance Eq Tag
derive newtype instance Ord Tag
derive newtype instance Show Tag

data Payload
  = PEmpty
  | PNum Number Boolean
  | PFull { k :: Int, lbl :: String } Tag

derive instance Generic Payload _
instance Eq Payload where eq = genericEq
instance Ord Payload where compare = genericCompare
instance Show Payload where show = genericShow

-- 6. ClosedRegion across Number & String payloads + boxed ADT OpIsTag guard (Bug #4)
data Shade = Light | Dark
data NumTree = NLeaf | NNode Shade Number String NumTree NumTree

buildNumTree :: Int -> NumTree -> NumTree
buildNumTree n acc =
  if n <= 0 then acc
  else buildNumTree (n - 1)
    (NNode (if mod n 2 == 0 then Light else Dark) 0.5 "x" acc NLeaf)

sumNumTree :: Boolean -> NumTree -> Number
sumNumTree flag t = case t of
  NLeaf -> if flag then 1.0 else 10.0
  NNode Light v _ l r -> v + sumNumTree flag l + sumNumTree flag r
  NNode Dark v _ l r -> (v * 2.0) + sumNumTree flag l + sumNumTree flag r

closedNumTotal :: Int -> Number
closedNumTotal n = sumNumTree true (buildNumTree n NLeaf)

isNLeaf :: NumTree -> Boolean
isNLeaf NLeaf = true
isNLeaf _ = false

testClosedBoxedGuard :: NumTree -> Number
testClosedBoxedGuard outer = sumNumTree (isNLeaf outer) (NNode Light 0.5 "a" NLeaf NLeaf)

main :: Effect Unit
main = do
  log ("thunks=" <> (opaque runThunks) (opaque 5) <> ";" <> (opaque runThunks) (opaque 0))
  log ("endos=" <> (opaque runEndos) (opaque 5) <> ";" <> (opaque runEndos) (opaque 0))
  log
    ( "arr=" <> show ((opaque sumInts) (opaque [1, 2, 3, 4])) <> "|"
        <> show ((opaque sumNums) (opaque [1.0, 2.5, 0.25])) <> "|"
        <> show ((opaque subNumsRight) (opaque [10.0, 4.0, 1.0])) <> "|"
        <> (opaque joinStrs) (opaque ["x", "y", "z"]) <> "|"
        <> show ((opaque allBools) (opaque [true, false, true])) <> "|"
        <> show ((opaque zipMulNums) (opaque [2.0, 3.0]) (opaque [0.5, 4.0]))
    )
  let nonAssocArr = opaque [1.0e16, (-1.0e16), 1.0, 1.0]
  log
    ( "trav=" <> show ((opaque travIdNum) (opaque [1.5, 2.5])) <> "|"
        <> show ((opaque travMaybeStr) (opaque ["a", "b"])) <> "|"
        <> show ((opaque travMaybeStr) (opaque ["a", "bad", "c"])) <> "|"
        <> show ((opaque travConstInt) (opaque [10, 20, 30])) <> "|"
        <> (opaque travConstStr) (opaque ["he", "llo"]) <> "|"
        <> show ((opaque travConstConj) (opaque [true, true, true])) <> "|"
        <> show ((opaque travConstNum) nonAssocArr) <> "|"
        <> show ((opaque travConstMulInt) (opaque [3, 5, 7]))
    )
  let
    p1 = opaque (PFull { k: 1, lbl: "a" } (Tag "t1"))
    p2 = opaque (PFull { k: 1, lbl: "b" } (Tag "t1"))
    pn = opaque (PNum (mkNaN unit) true)
    pn2 = opaque (PNum 1.5 true)
  log
    ( "gen=" <> show (p1 == p1) <> "|" <> show (p1 == p2) <> "|"
        <> show (compare p1 p2) <> "|" <> show (pn == pn) <> "|"
        <> show (compare pn pn2) <> "|" <> show p1 <> "|" <> show PEmpty
    )
  log
    ( "reg=" <> show ((opaque closedNumTotal) (opaque 4)) <> "|"
        <> show ((opaque testClosedBoxedGuard) (opaque NLeaf))
    )
`,
    pyFfi: `def opaque(x):
    return x

def mkNaN(_u):
    return float("nan")
`,
    jsFfi: `export const opaque = (x) => x;
export const mkNaN = () => NaN;
`,
    assertCodegen: (genRelease) => {
      // ThunkFusion triggers on all 4 scalar types.
      assert.match(genRelease, /__pypurs_fuse_\d+_thunkInt/);
      assert.match(genRelease, /__pypurs_fuse_\d+_thunkNum/);
      assert.match(genRelease, /__pypurs_fuse_\d+_thunkStrR/);
      assert.match(genRelease, /__pypurs_fuse_\d+_thunkStrL/);
      assert.match(genRelease, /__pypurs_fuse_\d+_thunkBool/);
      // CountedEndoFusion triggers on all 4 scalar types.
      assert.match(genRelease, /__pypurs_endo_w_\d+_0/);
      assert.match(genRelease, /__pypurs_endo_w_\d+_1/);
      assert.match(genRelease, /__pypurs_endo_w_\d+_2/);
      assert.match(genRelease, /__pypurs_endo_w_\d+_3/);
      // ArrayLoops inline native operators without curried Semiring/Ring/Semigroup calls.
      assert.doesNotMatch(genRelease, /m_Data__Semiring\.numAdd/);
      assert.doesNotMatch(genRelease, /m_Data__Semiring\.intAdd/);
      assert.doesNotMatch(genRelease, /m_Data__Semiring\.numMul/);
      assert.doesNotMatch(genRelease, /m_Data__Ring\.numSub/);
      assert.doesNotMatch(genRelease, /m_Data__Semigroup\.concatString/);
      assert.doesNotMatch(genRelease, /m_Data__HeytingAlgebra\.boolConj/);
      // Traversable Const associative folds inline while non-associative Number stays on traverseArrayImpl.
      assert.match(sliceFn(genRelease, 'travConstInt'), /_tacc/);
      assert.match(sliceFn(genRelease, 'travConstStr'), /_tacc/);
      assert.match(sliceFn(genRelease, 'travConstConj'), /_tacc/);
      assert.match(sliceFn(genRelease, 'travConstNum'), /traverseArrayImpl/);
      assert.match(sliceFn(genRelease, 'travConstMulInt'), /traverseArrayImpl/);
      // GenericDeforest eliminates Inl/Inr/Product allocations.
      assert.doesNotMatch(genRelease, /m_Data__Generic__Rep\.Inl/);
      assert.doesNotMatch(genRelease, /m_Data__Generic__Rep\.Inr/);
      assert.doesNotMatch(genRelease, /m_Data__Generic__Rep\.Product/);
      // ClosedRegion specializes closedNumTree, and does NOT mis-unbox outer in testClosedBoxedGuard.
      assert.match(genRelease, /__pypurs_reg_sumNumTree/);
      assert.match(sliceFn(genRelease, 'testClosedBoxedGuard'), /\(outer\)\[0\] == 0/);
      // Polymorphic and composed CountedEndoFusion emit guarded workers for multi-type call sites.
      assert.match(genRelease, /__pypurs_endo_w_\d+_4/);
      assert.match(genRelease, /__pypurs_endo_w_\d+_8/);
    },
  });
});

test('Matrix 2: IEEE-754 (NaN, -0.0, +/-Inf, remainder, non-associativity) and Int32/div/mod/bitwise edge cases', () => {
  runDifferentialMatrix('ieee754-i32', {
    pursSource: `module Main where

import Prelude
import Data.Array as Array
import Data.Foldable (foldl, foldr)
import Data.Int.Bits (and, complement, or, shl, shr, xor, zshr)
import Data.Number as Number
import Effect (Effect)
import Effect.Console (log)
import Partial.Unsafe (unsafePartial)

foreign import opaque :: forall a. a -> a
foreign import isNegZero :: Number -> Boolean

-- Non-associative Number TCO loop: MUST NOT be closed-form scalar-inducted!
numAccum :: Int -> Number -> Number
numAccum n acc =
  if n == 0 then acc
  else numAccum (n - 1) (acc + 0.1)

-- Bug #1 regression: LoopOpt.tryAdditiveCountLoop overflowing signed 32-bit Int!
modLoopOvf :: Int -> Int -> Int
modLoopOvf n acc =
  if n == 0 then acc
  else modLoopOvf (n - 1) (acc + mod n 5)

-- Bug #5 regression: ternary choosing -0.0 vs +0.0 must not collapse!
pickZero :: Boolean -> Number
pickZero b =
  let z = if b then (-0.0) else 0.0
  in z

-- Bug #6 regression: affine step with partial array index must not run at n == 0!
partialStepLoop :: Array Int -> Int -> Int -> Int
partialStepLoop xs = go
  where
  go n acc =
    if n == 0 then acc
    else go (n - 1) (acc + unsafePartial (Array.unsafeIndex xs 0))

-- Non-associative ThunkFusion & CountedEndoFusion on Number
thunkBigNum :: Int -> (Unit -> Number) -> (Unit -> Number)
thunkBigNum n th = if n == 0 then th else thunkBigNum (n - 1) (\\_ -> th unit + 0.1)

churchBigNum :: Int -> (Number -> Number) -> Number -> Number
churchBigNum n =
  if n == 0 then \\_ x -> x
  else let prev = churchBigNum (n - 1) in \\f x -> f (prev f x)

runNonAssocNum :: Int -> String
runNonAssocNum n =
  let
    a = thunkBigNum n (\\_ -> 0.0) unit
    b = churchBigNum n (\\x -> x + 0.1) 0.0
    c = (opaque numAccum) n 0.0
  in
    show a <> "|" <> show b <> "|" <> show c

main :: Effect Unit
main = do
  let
    posInf = (opaque 1.0) / (opaque 0.0)
    negInf = (opaque (-1.0)) / (opaque 0.0)
    nanVal = (opaque 0.0) / (opaque 0.0)
    negZero = (opaque (-1.0)) / posInf
    posZero = opaque 0.0
    divNegZero = (opaque 1.0) / negZero
    negDivNegZero = (opaque (-1.0)) / negZero
    -- Signed zero arithmetic
    z1 = isNegZero (negZero + negZero)
    z2 = isNegZero (negZero + posZero)
    z3 = isNegZero (negate posZero)
    z4 = isNegZero ((opaque pickZero) (opaque false))
    z5 = isNegZero ((opaque pickZero) (opaque true))
    -- min/max on -0.0 vs +0.0 (preserves exact operand zero sign)
    zMinMax =
      [ isNegZero (min negZero posZero)
      , isNegZero (min posZero negZero)
      , isNegZero (max negZero posZero)
      , isNegZero (max posZero negZero)
      ]
    -- Data.Number.remainder edge cases
    remVals =
      [ Number.remainder (opaque 5.5) (opaque 2.0)
      , Number.remainder (opaque (-5.5)) (opaque 2.0)
      , Number.remainder (opaque 5.5) (opaque (-2.0))
      , Number.remainder (opaque (-5.5)) (opaque (-2.0))
      , Number.remainder (opaque 7.75) (opaque 0.5)
      , Number.remainder (opaque 1.0) (opaque 0.0)
      , Number.remainder posInf (opaque 2.0)
      , Number.remainder (opaque 1.5) posInf
      , Number.remainder nanVal (opaque 2.0)
      ]
    remNegZero =
      [ isNegZero (Number.remainder negZero (opaque 1.0))
      , isNegZero (Number.remainder (opaque (-2.0)) (opaque 1.0))
      , isNegZero (Number.remainder posZero (opaque (-1.0)))
      ]
    -- NaN comparisons, min, max, compare, and NaN inside records and arrays
    n1 = (nanVal == nanVal)
    n2 = (nanVal /= nanVal)
    n3 = (nanVal < 1.0) || (nanVal <= 1.0) || (nanVal > 1.0) || (nanVal >= 1.0)
    n4 = show (compare nanVal 1.0) <> "," <> show (compare 1.0 nanVal) <> "," <> show (compare nanVal nanVal)
    n5 = show (min nanVal 2.5) <> "," <> show (max nanVal 2.5) <> "," <> show (min 2.5 nanVal) <> "," <> show (max 2.5 nanVal)
    nContainers =
      show ({ x: nanVal } == { x: nanVal }) <> ","
        <> show ({ a: 1, x: nanVal } == { a: 1, x: nanVal }) <> ","
        <> show ([nanVal] == [nanVal]) <> ","
        <> show ([1.0, nanVal] == [1.0, nanVal]) <> ","
        <> show (compare [nanVal] [1.0]) <> ","
        <> show (compare [1.0, nanVal] [1.0, 2.0])
    -- Int32Range forRangeInterval near top :: Int (2147483647 + 1 must wrap!)
    iTopRange = map (_ + 1) (Array.range (opaque 2147483645) (opaque 2147483647))
    -- Non-associativity in foldl vs foldr
    fl = foldl (+) 0.0 (opaque [1.0e16, (-1.0e16), 1.0])
    fr = foldr (+) 0.0 (opaque [1.0e16, (-1.0e16), 1.0])
    -- Int32 wraparound, float64-rounded intMul, negative div/mod, bitwise
    iOvf1 = (opaque 2147483647) + (opaque 1)
    iOvf2 = (opaque (-2147483648)) - (opaque 1)
    iOvf3 = negate (opaque (-2147483648))
    iMul1 = (opaque (-2128831035)) * (opaque 16777619)
    iMul2 = (opaque 100000000) * (opaque 100000000)
    iModLoop = (opaque modLoopOvf) (opaque 1000) (opaque 2147483000)
    iDivs =
      [ div (opaque 7) (opaque 2)
      , div (opaque (-7)) (opaque 2)
      , div (opaque 7) (opaque (-2))
      , div (opaque (-7)) (opaque (-2))
      , div (opaque (-8)) (opaque 2)
      , div (opaque (-8)) (opaque (-2))
      , div (opaque 42) (opaque 0)
      ]
    iMods =
      [ mod (opaque 7) (opaque 2)
      , mod (opaque (-7)) (opaque 2)
      , mod (opaque 7) (opaque (-2))
      , mod (opaque (-7)) (opaque (-2))
      , mod (opaque (-8)) (opaque 2)
      , mod (opaque (-8)) (opaque (-2))
      , mod (opaque 42) (opaque 0)
      ]
    iBits =
      [ and (opaque (-1)) (opaque 255)
      , or (opaque 0x12340000) (opaque 0x5678)
      , xor (opaque (-1)) (opaque 0x55555555)
      , shl (opaque 1) (opaque 31)
      , shr (opaque (-16)) (opaque 2)
      , zshr (opaque (-1)) (opaque 1)
      , complement (opaque 0)
      ]
    iStep0 = (opaque partialStepLoop) (opaque []) (opaque 0) (opaque 42)
    iStep3 = (opaque partialStepLoop) (opaque [7]) (opaque 3) (opaque 10)
  log ("inf=" <> show posInf <> "|" <> show negInf <> "|" <> show divNegZero <> "|" <> show negDivNegZero)
  log ("zero=" <> show z1 <> "," <> show z2 <> "," <> show z3 <> "," <> show z4 <> "," <> show z5 <> "|" <> show zMinMax <> "|" <> show (negZero == posZero) <> "|" <> show (compare negZero posZero) <> "|" <> show negZero)
  log ("rem=" <> show remVals <> "|" <> show remNegZero)
  log ("nan=" <> show nanVal <> "|" <> show n1 <> "," <> show n2 <> "," <> show n3 <> "|" <> n4 <> "|" <> n5 <> "|" <> nContainers)
  log ("assoc=" <> show fl <> "|" <> show fr <> "|" <> (opaque runNonAssocNum) (opaque 30))
  log ("i32=" <> show iOvf1 <> "," <> show iOvf2 <> "," <> show iOvf3 <> "," <> show iMul1 <> "," <> show iMul2 <> "," <> show iModLoop <> "|" <> show iTopRange)
  log ("div=" <> show iDivs <> " mod=" <> show iMods)
  log ("bits=" <> show iBits <> " step=" <> show iStep0 <> "," <> show iStep3)
`,
    pyFfi: `import math
def opaque(x):
    return x
def isNegZero(x):
    return x == 0.0 and math.copysign(1.0, x) < 0.0
`,
    jsFfi: `export const opaque = (x) => x;
export const isNegZero = (x) => Object.is(x, -0);
`,
    assertCodegen: (genRelease) => {
      // LoopOpt.tryScalarInduction must NOT optimize Number loop into multiplication.
      assert.doesNotMatch(sliceFn(genRelease, 'numAccum_u'), /n \* 0\.1/);
      // Int32Range MUST preserve wrap32 after LoopOpt.tryAdditiveCountLoop.
      assert.match(sliceFn(genRelease, 'modLoopOvf_u'), /return \(\(\(acc \+ 0x80000000\)/);
      // Peephole MUST NOT collapse pickZero to constant (-0.0): assert branch and both signed zeros.
      const pickZeroBlock = sliceFn(genRelease, 'pickZero');
      assert.match(pickZeroBlock, /\(-0\.0\)/);
      assert.match(pickZeroBlock, /(?<!-)0\.0/);
      assert.match(pickZeroBlock, /\bif\b/);
      // LoopOpt.tryScalarInduction MUST guard partial step with n > 0 inside partialStepLoop.
      assert.match(sliceFn(genRelease, 'partialStepLoop'), /if \(n > 0\):/);
    },
  });
});

test('Matrix 3: heterogeneous records (2..12 fields), aliasing, escaping closures, Unicode, and perturbations', () => {
  runDifferentialMatrix('records-aliasing-unicode', {
    pursSource: `module Main where

import Prelude
import Control.Monad.Rec.Class (Step(..), tailRecM)
import Control.Monad.ST as ST
import Control.Monad.ST.Ref as STRef
import Data.Array as Array
import Data.Array.ST as STArray
import Data.Array.ST.Partial as STPartial
import Data.Char (toCharCode)
import Data.Maybe (Maybe(..))
import Data.Newtype (class Newtype)
import Data.String.CodePoints as CP
import Data.String.CodeUnits as CU
import Data.Tuple (Tuple(..))
import Effect (Effect)
import Effect.Console (log)
import Partial.Unsafe (unsafePartial)

foreign import opaque :: forall a. a -> a

newtype Meter = Meter Number
derive instance Newtype Meter _
derive newtype instance Show Meter

-- 2-field record with Python keyword field names (field-name perturbation)
type KwRec = { "from" :: Int, "class" :: String }

stepKw :: Int -> KwRec -> KwRec
stepKw n r =
  if n == 0 then r
  else stepKw (n - 1) (r { "from" = r."from" + 3, "class" = if n == 1 then "end" else r."class" })

-- 6-field heterogeneous record with 1-param TCO loop
type Rec6 = { a :: Int, b :: Number, c :: String, d :: Boolean, e :: Maybe Int, f :: Meter }

stepRec6 :: Rec6 -> Rec6
stepRec6 r =
  if r.a >= 5 then r
  else stepRec6 (r { a = r.a + 1, b = r.b + 0.5, d = not r.d, e = Just r.a })

-- 12-field heterogeneous record with 3-param TCO loop (i, n, r)
type Rec12 =
  { f01 :: Int, f02 :: Number, f03 :: String, f04 :: Boolean
  , f05 :: Int, f06 :: Number, f07 :: String, f08 :: Boolean
  , f09 :: Int, f10 :: Number, f11 :: Maybe String, f12 :: { inner :: Int }
  }

stepRec12 :: Int -> Int -> Rec12 -> Rec12
stepRec12 i n r =
  if i >= n then r
  else stepRec12 (i + 1) n
    ( r
        { f01 = r.f01 + i
        , f02 = r.f02 + 0.25
        , f04 = not r.f04
        , f05 = r.f05 + 2
        , f10 = r.f10 + 0.5
        , f12 = r.f12 { inner = r.f12.inner + 1 }
        }
    )

-- NestedState: nested Tuple/Record accumulator with mixed scalar types
stepNested :: Int -> Int -> Tuple { k :: Int, s :: String } { x :: Number, ok :: Boolean } -> Tuple { k :: Int, s :: String } { x :: Number, ok :: Boolean }
stepNested i n st@(Tuple a b) =
  if i >= n then st
  else stepNested (i + 1) n
    (Tuple { k: a.k + i + 1, s: if i == 2 then "two" else a.s } { x: b.x + 0.5, ok: not b.ok })

-- WhileDict: ST tailRecM loop over flat heterogeneous record state
runStTailRec :: Int -> Number
runStTailRec n = ST.run do
  r <- STRef.new 0.0
  tailRecM
    ( \\st ->
        if st.i >= n then do
          v <- STRef.read r
          pure (Done (st.acc + v))
        else do
          _ <- STRef.modify (_ + 0.125) r
          pure (Loop { i: st.i + 1, acc: st.acc + (if st.sign then 0.5 else (-0.25)), sign: not st.sign })
    )
    { i: 0, acc: 0.0, sign: true }

-- Bug #3 regression: interior mutable dict aliasing MUST fall back safely!
type AliasRec = { nested :: { x :: Int }, saved :: { x :: Int } }

stepAlias :: Int -> AliasRec -> AliasRec
stepAlias n r =
  if n == 0 then r
  else stepAlias (n - 1) (r { nested = r.nested { x = r.nested.x + 1 }, saved = r.nested })

-- Bug #2 + #7 regressions: STArray.pop discard/use + STArray & STRef aliasing!
testStAliasing :: Int -> String
testStAliasing k = ST.run do
  arr <- STArray.thaw [10, 20, 30, 40]
  let aliasArr = arr
  -- Discard pop payload (must still pop!)
  m1 <- STArray.pop arr
  lenAfterPop1 <- case m1 of
    Just _ -> STArray.length aliasArr
    _ -> pure (-1)
  -- Use pop payload (must pop before reading length!)
  m2 <- STArray.pop aliasArr
  pop2Info <- case m2 of
    Just v -> do
      l <- STArray.length arr
      pure (show v <> ":" <> show l)
    Nothing -> pure "none"
  -- Mutate via alias and read back via original (SubscriptCse must not serve stale read)
  v0 <- unsafePartial (STPartial.peek 1 arr)
  aliasSum <- if v0 > 0 then do
    _ <- STArray.poke 1 (99 + k) aliasArr
    v1 <- unsafePartial (STPartial.peek 1 arr)
    v2 <- unsafePartial (STPartial.peek 1 arr)
    pure (v0 + v1 + v2)
  else pure 0
  -- STRef aliasing
  r1 <- STRef.new 1.5
  let r2 = r1
  _ <- STRef.write 4.25 r2
  rv <- STRef.read r1
  pure (show lenAfterPop1 <> "|" <> pop2Info <> "|" <> show aliasSum <> "|" <> show rv)

-- Escaping closures built inside TCO loop & ST.for loop (FreezeLoopCaptures)
buildClosuresTco :: Int -> Array (Int -> String) -> Array (Int -> String)
buildClosuresTco n acc =
  if n <= 0 then acc
  else
    let tag = "c" <> show n <> ":"
    in buildClosuresTco (n - 1) (Array.snoc acc (\\x -> tag <> show (x + n)))

buildClosuresSt :: Int -> Array (Number -> Number)
buildClosuresSt n = ST.run do
  out <- STArray.new
  ST.for 0 n \\i -> do
    let bump = if mod i 2 == 0 then 0.5 else 0.25
    _ <- STArray.push (\\x -> x + bump) out
    pure unit
  STArray.freeze out

-- Unicode CodeUnits vs CodePoints (empty, NUL, ASCII, BMP, astral emoji)
testUnicode :: String -> String -> String -> String -> String -> String
testUnicode emptyS nulS ascii bmp astral =
  let
    cuUnits s = show (map toCharCode (CU.toCharArray s))
    cuInfo s =
      show (CU.length s) <> ","
        <> show (map toCharCode (CU.charAt 1 s)) <> ","
        <> cuUnits (CU.take 2 s) <> ","
        <> cuUnits (CU.drop 1 s) <> ","
        <> cuUnits (CU.slice (-2) 99 s)
    cpInfo s =
      show (CP.length s) <> ","
        <> CP.take 2 s <> ","
        <> CP.drop 1 s <> ","
        <> show (CP.codePointAt 1 s) <> ","
        <> show (CP.splitAt 1 s).before <> "/" <> show (CP.splitAt 1 s).after <> ","
        <> show (Array.length (CP.toCodePointArray s)) <> ","
        <> CP.fromCodePointArray (CP.toCodePointArray s)
    emptyNul =
      show (emptyS == "") <> "," <> show (emptyS < nulS) <> ","
        <> show (CU.length emptyS) <> "," <> show (CP.length emptyS) <> ","
        <> show (CU.length nulS) <> "," <> show (CP.length nulS) <> ","
        <> cuUnits nulS <> "," <> show (nulS == "a\\x00b") <> ","
        <> show (compare nulS "a\\x01b") <> "," <> show (emptyS <> nulS == nulS) <> ","
        <> show (map toCharCode (CU.toCharArray (CP.fromCodePointArray (CP.toCodePointArray nulS))))
  in
    emptyNul <> "||" <> cuInfo ascii <> ";" <> cuInfo bmp <> ";" <> cuInfo astral <> "||" <> cpInfo ascii <> ";" <> cpInfo bmp <> ";" <> cpInfo astral

main :: Effect Unit
main = do
  let
    kw0 = opaque { "from": 1, "class": "init" }
    kw1 = (opaque stepKw) (opaque 4) kw0
    r6_0 = opaque { a: 0, b: 1.0, c: "six", d: false, e: Nothing, f: Meter 2.5 }
    r6_1 = (opaque stepRec6) r6_0
    r12_0 :: Rec12
    r12_0 = opaque
      { f01: 0, f02: 1.0, f03: "a", f04: false
      , f05: 1, f06: 2.0, f07: "b", f08: true
      , f09: 3, f10: 4.0, f11: Just "ok", f12: { inner: 0 }
      }
    r12_1 = (opaque stepRec12) (opaque 0) (opaque 4) r12_0
    Tuple na nb = (opaque stepNested) (opaque 0) (opaque 4) (opaque (Tuple { k: 0, s: "z" } { x: 1.0, ok: false }))
    stTr = (opaque runStTailRec) (opaque 6)
    al0 = opaque { nested: { x: 0 }, saved: { x: -1 } }
    al1 = (opaque stepAlias) (opaque 3) al0
    cls1 = map (\\f -> f 10) ((opaque buildClosuresTco) (opaque 4) (opaque []))
    cls2 = map (\\f -> f 1.0) ((opaque buildClosuresSt) (opaque 4))
  log ("kw=" <> show kw1."from" <> "," <> kw1."class" <> "," <> show kw0."from")
  log ("r6=" <> show r6_1.a <> "," <> show r6_1.b <> "," <> show r6_1.d <> "," <> show r6_1.e <> "," <> show r6_0.a)
  log ("r12=" <> show r12_1.f01 <> "," <> show r12_1.f02 <> "," <> show r12_1.f04 <> "," <> show r12_1.f05 <> "," <> show r12_1.f10 <> "," <> show r12_1.f12.inner <> "," <> show r12_0.f12.inner)
  log ("nest=" <> show na.k <> "," <> na.s <> "," <> show nb.x <> "," <> show nb.ok <> "|st=" <> show stTr)
  log ("alias=" <> show al1.nested.x <> "," <> show al1.saved.x <> "," <> show al0.nested.x <> "|" <> (opaque testStAliasing) (opaque 0))
  log ("closures=" <> show cls1 <> "|" <> show cls2)
  log ("uni=" <> (opaque testUnicode) (opaque "") (opaque "a\\x00b") (opaque "abcd") (opaque "hé€中") (opaque "a🐍😀z"))
`,
    pyFfi: `def opaque(x):
    return x
`,
    jsFfi: `export const opaque = (x) => x;
`,
    assertCodegen: (genRelease) => {
      // TcoRecordOpt fires on 1-param, 2-param, and 3-param heterogeneous records (2..12 fields).
      assert.match(sliceFn(genRelease, 'stepKw_u'), /_ru0/);
      assert.match(sliceFn(genRelease, 'stepRec6'), /_ru0/);
      assert.match(sliceFn(genRelease, 'stepRec12_u'), /_ru0/);
      // TcoRecordOpt falls back cleanly (no _ruN) on interior mutable dict aliasing.
      assert.doesNotMatch(sliceFn(genRelease, 'stepAlias_u'), /_ru\d+/);
      // NestedState and WhileDict scalarize nested/ST record state.
      assert.match(sliceFn(genRelease, 'stepNested_u'), /_ns_/);
      assert.match(sliceFn(genRelease, 'runStTailRec'), /_el_/);
      // MaybeDeforest preserves arr.pop() side effect even when payload is discarded.
      assert.match(sliceFn(genRelease, 'testStAliasing'), /\(arr\)\.pop\(\)/);
    },
  });
});

test('Matrix 4: adversarial hardening regressions (TcoRecordOpt hygiene/single-cond, LoopOpt laziness/partial/hygiene, SubscriptCse, InlineLeaf shadowing, MaybeDeforest heap reorder, Traversable strictness)', () => {
  runDifferentialMatrix('adversarial-hardening', {
    pursSource: `module Main where

import Prelude
import Control.Monad.ST (ST)
import Control.Monad.ST as ST
import Data.Array as Array
import Data.Array.ST (STArray)
import Data.Array.ST as STArray
import Data.Array.ST.Partial as STPartial
import Data.Const (Const(..))
import Data.Function.Uncurried (Fn2, mkFn2, runFn2)
import Data.Maybe (Maybe(..))
import Data.Monoid.Conj (Conj(..))
import Data.Monoid.Disj (Disj(..))
import Data.Newtype (unwrap)
import Data.Traversable (traverse)
import Effect (Effect)
import Effect.Console (log)
import Partial.Unsafe (unsafePartial)

foreign import opaque :: forall a. a -> a
foreign import forceVal :: forall a. a -> Effect a
foreign import resetCounter :: Effect Unit
foreign import readCounter :: Effect Int
foreign import checkDoneCounted :: Int -> Boolean
foreign import bumpBool :: Boolean -> Int -> Boolean
foreign import exprPokeAndAdd :: forall r. STArray r Int -> Int -> Int

-- 1. TcoRecordOpt hygiene: parameter named _ru0 (and _ru1) must not collide with temps
stepRu :: Int -> { x :: Int, y :: Int } -> { x :: Int, y :: Int }
stepRu _ru0 r =
  if _ru0 <= 0 then r
  else stepRu (_ru0 - 1) (r { x = r.x + _ru0, y = r.y + _ru0 * 10 })

stepRu2 :: Int -> Int -> { x :: Int, y :: Int } -> { x :: Int, y :: Int }
stepRu2 _ru0 _ru1 r =
  if _ru0 <= 0 then r
  else stepRu2 (_ru0 - 1) (_ru1 + 1) (r { x = r.x + _ru0, y = r.y + _ru1 })

-- 2. TcoRecordOpt single evaluation of cond on iteration 0 (do-while shape)
stepCounted :: Int -> { x :: Int, y :: Int } -> { x :: Int, y :: Int }
stepCounted n r =
  if checkDoneCounted n then r
  else stepCounted (n - 1) (r { x = r.x + n, y = r.y + 1 })

-- 3. LoopOpt.tryThunkFusion: Boolean short-circuit laziness + partial affine step + _tv hygiene
--    Use inner 2-param go n th so LoopOpt.tryThunkFusion sees (n, th) directly!
thunkOr :: Boolean -> Int -> (Unit -> Boolean) -> (Unit -> Boolean)
thunkOr flag = go
  where
  go n th =
    if n == 0 then th
    else go (n - 1) (\\_ -> flag || th unit)

thunkAnd :: Boolean -> Int -> (Unit -> Boolean) -> (Unit -> Boolean)
thunkAnd flag = go
  where
  go n th =
    if n == 0 then th
    else go (n - 1) (\\_ -> flag && th unit)

thunkPartialStep :: Array Int -> Int -> (Unit -> Int) -> (Unit -> Int)
thunkPartialStep xs = go
  where
  go n th =
    if n == 0 then th
    else go (n - 1) (\\_ -> th unit + unsafePartial (Array.unsafeIndex xs 0))

thunkHygiene :: Int -> Int -> (Unit -> Int) -> (Unit -> Int)
thunkHygiene _tv = go
  where
  go n th =
    if n == 0 then th
    else go (n - 1) (\\_ -> th unit * 2 + _tv)

-- 4. SubscriptCse: direct multi-arg ST worker + single-expression mutation + closure capture
mutateDirect :: forall r. Int -> STArray r Int -> ST r Unit
mutateDirect k arr = do
  _ <- STArray.poke 1 (900 + k) arr
  _ <- STArray.poke 0 (100 + k) arr
  pure unit

checkParam :: forall r. STArray r Int -> ST r Int
checkParam arr = do
  v0 <- unsafePartial (STPartial.peek 1 arr)
  if v0 > 0 then do
    mutateDirect 9 arr
    v1 <- unsafePartial (STPartial.peek 1 arr)
    v2 <- unsafePartial (STPartial.peek 1 arr)
    pure (v1 + v2)
  else pure 0

checkExprMut :: Int -> Int
checkExprMut seed = ST.run do
  arr <- STArray.thaw [10, 20 + seed, 30]
  frozen <- STArray.unsafeFreeze arr
  pure
    ( unsafePartial (Array.unsafeIndex frozen 1)
        + exprPokeAndAdd arr 990
        + unsafePartial (Array.unsafeIndex frozen 1)
        + unsafePartial (Array.unsafeIndex frozen 1)
    )

pokeRet :: forall r. STArray r Int -> Int -> ST r Int
pokeRet arr v = do
  _ <- STArray.poke 1 v arr
  pure 5

exprMutDirect :: forall r. STArray r Int -> ST r Int
exprMutDirect arr = do
  a <- unsafePartial (STPartial.peek 1 arr)
  b <- pokeRet arr 500
  c <- unsafePartial (STPartial.peek 1 arr)
  d <- unsafePartial (STPartial.peek 1 arr)
  pure (a + b + c + d)

checkClosureSub :: Int -> Int
checkClosureSub k = ST.run do
  arr <- STArray.thaw [1, 20 + k, 3]
  v0 <- unsafePartial (STPartial.peek 1 arr)
  reader <- if v0 > 0 then do
    let _u = v0 + v0
    pure (\\_ -> unsafePartial (STPartial.peek 1 arr))
  else pure (\\_ -> pure 0)
  _ <- STArray.poke 1 777 arr
  reader unit

-- 5. InlineLeaf shadowing: parameter and local let named addOne_u
addOne :: Int -> Int -> Int
addOne a b = a + b + 1

callShadowParam :: Fn2 Int Int Int -> Int -> Int -> Int
callShadowParam addOne_u x y = runFn2 addOne_u x y

callShadowLet :: Int -> Int -> Int
callShadowLet x y =
  let addOne_u = mkFn2 (\\a b -> a * b + 100)
  in runFn2 addOne_u x y

-- 6. MaybeDeforest: STArray.peek expression-level reorder across mutation and lambda
mutateFirst :: forall r. STArray r Int -> Int -> Int
mutateFirst arr k = exprPokeAndAdd arr (999 + k)

peekExprReorder :: Int -> Int
peekExprReorder k = ST.run do
  arr <- STArray.thaw [10, 20]
  m <- STArray.peek 0 arr
  pure case m of
    Nothing -> 0
    Just v -> mutateFirst arr k + v

peekLambdaDefer :: Int -> Int
peekLambdaDefer k = ST.run do
  arr <- STArray.thaw [10, 20]
  m <- STArray.peek 0 arr
  let
    f = case m of
      Nothing -> \\_ -> (-1)
      Just v -> \\_ -> v
  _ <- STArray.poke 0 (888 + k) arr
  pure (f unit)

-- 7. Traversable.emitConstFold strictness on Const (Conj ...) and Const (Disj ...)
travConjCount :: Array Int -> Boolean
travConjCount xs = unwrap (unwrap (traverse (\\x -> Const (Conj (bumpBool false x))) xs))

travDisjCount :: Array Int -> Boolean
travDisjCount xs = unwrap (unwrap (traverse (\\x -> Const (Disj (bumpBool true x))) xs))

main :: Effect Unit
main = do
  let
    ru1 = (opaque stepRu) (opaque 4) (opaque { x: 1, y: 2 })
    ru2 = (opaque stepRu2) (opaque 3) (opaque 10) (opaque { x: 0, y: 0 })
  resetCounter
  z0 <- readCounter
  c3 <- forceVal ((opaque stepCounted) (opaque (3 + z0)) (opaque { x: 0, y: 0 }))
  cnt3 <- readCounter
  resetCounter
  z1 <- readCounter
  c0 <- forceVal ((opaque stepCounted) (opaque z1) (opaque { x: 7, y: 8 }))
  cnt0 <- readCounter
  let
    tOr = (opaque thunkOr) (opaque true) (opaque 1) (\\_ -> unsafePartial (Array.unsafeIndex (opaque []) 0)) unit
    tAnd = (opaque thunkAnd) (opaque false) (opaque 1) (\\_ -> unsafePartial (Array.unsafeIndex (opaque []) 0)) unit
    tStep0Fn = (opaque thunkPartialStep) (opaque []) (opaque 0) (\\_ -> 42)
    tStep3Fn = (opaque thunkPartialStep) (opaque [7]) (opaque 3) (\\_ -> 10)
    tHygFn = (opaque thunkHygiene) (opaque 3) (opaque 3) (\\_ -> 1)
    cse1 = ST.run do
      arr <- STArray.thaw [10, 20, 30]
      (opaque checkParam) arr
    cse2 = ST.run do
      arr <- STArray.thaw [10, 20, 30]
      (opaque exprMutDirect) arr
    cse3 = (opaque checkExprMut) (opaque 0)
    cse4 = (opaque checkClosureSub) (opaque 0)
    sh1 = (opaque callShadowParam) (opaque (mkFn2 (\\a b -> a * b))) (opaque 6) (opaque 7)
    sh2 = (opaque callShadowLet) (opaque 6) (opaque 7)
    sh3 = (opaque addOne) (opaque 6) (opaque 7)
    md1 = (opaque peekExprReorder) (opaque 0)
    md2 = (opaque peekLambdaDefer) (opaque 0)
  resetCounter
  z2 <- readCounter
  conjRes <- forceVal ((opaque travConjCount) (opaque [z2, 1, 2, 3]))
  conjCnt <- readCounter
  resetCounter
  z3 <- readCounter
  disjRes <- forceVal ((opaque travDisjCount) (opaque [z3, 1, 2, 3]))
  disjCnt <- readCounter
  log ("ru=" <> show ru1.x <> "," <> show ru1.y <> "|" <> show ru2.x <> "," <> show ru2.y)
  log ("cnt=" <> show c3.x <> "," <> show c3.y <> ":" <> show cnt3 <> "|" <> show c0.x <> "," <> show c0.y <> ":" <> show cnt0)
  log ("thunk=" <> show tOr <> "," <> show tAnd <> "|" <> show (tStep0Fn unit) <> "," <> show (tStep3Fn unit) <> "|" <> show (tHygFn unit))
  log ("cse=" <> show cse1 <> "," <> show cse2 <> "," <> show cse3 <> "," <> show cse4)
  log ("shadow=" <> show sh1 <> "," <> show sh2 <> "," <> show sh3)
  log ("maybe=" <> show md1 <> "," <> show md2)
  log ("trav=" <> show conjRes <> ":" <> show conjCnt <> "|" <> show disjRes <> ":" <> show disjCnt)
`,
    pyFfi: `_cnt = [0]

def opaque(x):
    return x

def forceVal(x):
    return x

def resetCounter():
    _cnt[0] = 0
    return None

def readCounter():
    return _cnt[0]

def checkDoneCounted(n):
    _cnt[0] += 1
    return n <= 0

def bumpBool(val, _x):
    _cnt[0] += 1
    return val

def exprPokeAndAdd(arr, v):
    arr[0] = v
    arr[1] = v
    return 5
`,
    jsFfi: `let _cnt = 0;
export const opaque = (x) => x;
export const forceVal = (x) => () => x;
export const resetCounter = () => { _cnt = 0; };
export const readCounter = () => _cnt;
export const checkDoneCounted = (n) => { _cnt += 1; return n <= 0; };
export const bumpBool = (val) => (_x) => { _cnt += 1; return val; };
export const exprPokeAndAdd = (arr) => (v) => { arr[0] = v; arr[1] = v; return 5; };
`,
    assertCodegen: (genRelease) => {
      // TcoRecordOpt still optimizes stepRu_u and stepRu2_u using collision-free _ruN temps.
      const stepRuBlock = sliceFn(genRelease, 'stepRu_u');
      assert.match(stepRuBlock, /_ru1\s*=/);
      assert.doesNotMatch(stepRuBlock, /^\s*_ru0\s*=\s*r\[/m);
      const stepRu2Block = sliceFn(genRelease, 'stepRu2_u');
      assert.match(stepRu2Block, /_ru2\s*=/);
      // TcoRecordOpt optimizes stepCounted_u with do-while cond check at bottom (not duplicated at top of while True).
      const stepCountedBlock = sliceFn(genRelease, 'stepCounted_u');
      assert.match(stepCountedBlock, /_ru0\s*=/);
      assert.doesNotMatch(stepCountedBlock, /while True:\n\s+if checkDoneCounted/);
      // LoopOpt.tryThunkFusion guards non-atomic affine step with n > 0 and rejects short-circuit || / &&.
      assert.match(sliceFn(genRelease, 'thunkPartialStep'), /if \(n > 0\):/);
      assert.match(sliceFn(genRelease, 'thunkPartialStep'), /def _fused/);
      assert.doesNotMatch(sliceFn(genRelease, 'thunkOr'), /def _fused/);
      assert.doesNotMatch(sliceFn(genRelease, 'thunkAnd'), /def _fused/);
      const thunkHygBlock = sliceFn(genRelease, 'thunkHygiene');
      assert.match(thunkHygBlock, /def _fused/);
      assert.match(thunkHygBlock, /_tv0\s*=/);
      // InlineLeaf keeps shadowed local parameter/let `addOne_u` calls intact.
      assert.match(sliceFn(genRelease, 'callShadowParam_u'), /addOne_u\(x, y\)/);
      // SubscriptCse must not hoist stale `_cse0 = (arr)[1]` across direct ST mutation or expr mutation.
      assert.doesNotMatch(sliceFn(genRelease, 'checkParam_e'), /_cse0/);
      assert.doesNotMatch(sliceFn(genRelease, 'checkExprMut'), /_cse0/);
      // MaybeDeforest must not reorder STArray.peek (arr)[0] across mutateFirst or defer into lambda.
      const peekReorderBlock = sliceFn(genRelease, 'peekExprReorder');
      assert.doesNotMatch(peekReorderBlock, /mutateFirst[\s\S]*?\+\s*\(arr\)\[0\]/);
      const peekLambdaBlock = sliceFn(genRelease, 'peekLambdaDefer');
      assert.doesNotMatch(peekLambdaBlock, /lambda[^:\n]*:\s*\(arr\)\[0\]/);
      // Traversable.emitConstFold binds step temp before and/or so callback runs strictly on every element.
      const conjBlock = sliceFn(genRelease, 'travConjCount');
      assert.match(conjBlock, /_tacc/);
      assert.match(conjBlock, /_tv\d*\s*=/);
      const disjBlock = sliceFn(genRelease, 'travDisjCount');
      assert.match(disjBlock, /_tacc/);
      assert.match(disjBlock, /_tv\d*\s*=/);
    },
  });
});

test('Matrix 5: Peephole PyStr UCS-4 ordering parity (Release vs --dev) and Int32Range.refineCmp unboundedIv', async () => {
  const dir = sharedDir;
  fs.writeFileSync(
    path.join(dir, 'src', 'Main.purs'),
    `module Main where

import Prelude
import Effect (Effect)
import Effect.Console (log)

foreign import opaque :: forall a. a -> a

cmpBranchLt :: Boolean -> Boolean
cmpBranchLt b = (if b then "\\xE000" else "\\xE000") < (if b then "😀" else "😀")

cmpBranchLte :: Boolean -> Boolean
cmpBranchLte b = (if b then "\\xE000" else "\\xE000") <= (if b then "😀" else "😀")

cmpBranchGt :: Boolean -> Boolean
cmpBranchGt b = (if b then "\\xE000" else "\\xE000") > (if b then "😀" else "😀")

cmpBranchGte :: Boolean -> Boolean
cmpBranchGte b = (if b then "\\xE000" else "\\xE000") >= (if b then "😀" else "😀")

cmpBranchEq :: Boolean -> Boolean
cmpBranchEq b = (if b then "\\xE000" else "\\xE000") == (if b then "😀" else "😀")

cmpBranchNeq :: Boolean -> Boolean
cmpBranchNeq b = (if b then "\\xE000" else "\\xE000") /= (if b then "😀" else "😀")

main :: Effect Unit
main = do
  let b = opaque true
  log
    ( show ((opaque cmpBranchLt) b) <> ","
        <> show ((opaque cmpBranchLte) b) <> ","
        <> show ((opaque cmpBranchGt) b) <> ","
        <> show ((opaque cmpBranchGte) b) <> ","
        <> show ((opaque cmpBranchEq) b) <> ","
        <> show ((opaque cmpBranchNeq) b)
    )
`,
  );
  fs.writeFileSync(path.join(dir, 'src', 'Main.py'), 'def opaque(x):\n    return x\n');
  fs.writeFileSync(path.join(dir, 'src', 'Main.js'), 'export const opaque = (x) => x;\n');

  for (const stale of [
    'output/Main',
    'output/_ps/m_Main.py',
    'output/_ps/f_Main.py',
    'output-dev/Main',
    'output-dev/_ps/m_Main.py',
    'output-dev/_ps/f_Main.py',
  ]) {
    fs.rmSync(path.join(dir, stale), { recursive: true, force: true });
  }

  execFileSync('node', ['--stack-size=4096', jsBin, '--main', 'Main', '--bundle', '--quiet'], {
    cwd: dir,
    env: ensureSpagoEnv(root),
    stdio: 'pipe',
  });
  execFileSync(
    'node',
    ['--stack-size=4096', jsBin, '--main', 'Main', '--dev', '--output', 'output-dev', '--quiet'],
    {
      cwd: dir,
      env: ensureSpagoEnv(root),
      stdio: 'pipe',
    },
  );

  const genRelease = fs.readFileSync(path.join(dir, 'output', '_ps', 'm_Main.py'), 'utf8');
  assert.match(sliceFn(genRelease, 'cmpBranchLt'), /return True/);
  assert.match(sliceFn(genRelease, 'cmpBranchLte'), /return True/);
  assert.match(sliceFn(genRelease, 'cmpBranchGt'), /return False/);
  assert.match(sliceFn(genRelease, 'cmpBranchGte'), /return False/);
  assert.match(sliceFn(genRelease, 'cmpBranchEq'), /return False/);
  assert.match(sliceFn(genRelease, 'cmpBranchNeq'), /return True/);

  for (const py of pythons) {
    const modOut = execFileSync(py, ['output/Main/main.py'], { cwd: dir, encoding: 'utf8' }).trim();
    const bunOut = execFileSync(py, ['output/Main/main.bundle.py'], {
      cwd: dir,
      encoding: 'utf8',
    }).trim();
    const devOut = execFileSync(py, ['output-dev/Main/main.py'], {
      cwd: dir,
      encoding: 'utf8',
    }).trim();
    assert.equal(modOut, 'true,true,false,false,false,true', `UCS-4 modular mismatch on ${py}`);
    assert.equal(bunOut, devOut, `UCS-4 bundle vs --dev mismatch on ${py}`);
    assert.equal(modOut, devOut, `UCS-4 Release vs --dev mismatch on ${py}`);
  }

  // Direct AST regression for Int32Range.refineCmp on an unwrapped variable (unboundedIv).
  const Int32Range = await import(path.join(root, 'output/Pypurs.PyPass.Int32Range/index.js'));
  const Interval = await import(
    path.join(root, 'output/Pypurs.PyPass.Int32Range.Interval/index.js')
  );
  const PyAst = await import(path.join(root, 'output/Pypurs.PyAst/index.js'));
  const CoreFn = await import(
    path.join(root, 'output/PureScript.Backend.Optimizer.CoreFn/index.js')
  );
  const MaybeMod = await import(path.join(root, 'output/Data.Maybe/index.js'));
  const SetMod = await import(path.join(root, 'output/Data.Set/index.js'));

  const vAcc = PyAst.PyVar.create(
    CoreFn.Qualified.create(MaybeMod.Nothing.value)(PyAst.PyGenIdent.create('acc')),
  );
  const vN = PyAst.PyVar.create(
    CoreFn.Qualified.create(MaybeMod.Nothing.value)(PyAst.PyGenIdent.create('n')),
  );
  const wrapAcc = Interval.wrap32(vAcc);
  const testMod = {
    name: CoreFn.ModuleName('Test.Range'),
    imports: [],
    hasForeign: false,
    usesRuntime: false,
    runtimeHelpers: SetMod.empty,
    ctors: [],
    decls: [
      PyAst.PyDef.create({
        name: PyAst.PyGenIdent.create('f'),
        params: [PyAst.PyGenIdent.create('n'), PyAst.PyGenIdent.create('acc')],
        body: [
          PyAst.PyWhile.create(PyAst.PyBinary.create(PyAst.PyGt.value)(vN)(PyAst.PyInt.create(0)))([
            PyAst.PyAssign.create(vAcc)(
              PyAst.PyBinary.create(PyAst.PyAdd.value)(vAcc)(PyAst.PyInt.create(1)),
            ),
            PyAst.PyAssign.create(vN)(
              PyAst.PyBinary.create(PyAst.PySub.value)(vN)(PyAst.PyInt.create(1)),
            ),
          ]),
          // Refining unwrapped acc with `acc > 0` MUST NOT clamp acc.hi to i32Max!
          PyAst.PyIf.create(PyAst.PyBinary.create(PyAst.PyGt.value)(vAcc)(PyAst.PyInt.create(0)))([
            PyAst.PyReturn.create(MaybeMod.Just.create(wrapAcc)),
          ])([]),
          // Refining unwrapped acc with `acc < 10` MUST NOT clamp acc.lo to i32Min!
          PyAst.PyIf.create(PyAst.PyBinary.create(PyAst.PyLt.value)(vAcc)(PyAst.PyInt.create(10)))([
            PyAst.PyReturn.create(MaybeMod.Just.create(wrapAcc)),
          ])([]),
          PyAst.PyReturn.create(MaybeMod.Just.create(wrapAcc)),
        ],
      }),
    ],
    localExports: [],
    foreignExports: [],
    reExports: [],
  };

  const optMod = Int32Range.optimizeModule(testMod);
  const body = optMod.decls[0].value0.body;
  // Both `if acc > 0` and `if acc < 10` returns must STILL wrap `acc` with wrap32!
  const retGt = body[1].value1[0].value0.value0;
  const retLt = body[2].value1[0].value0.value0;
  assert.equal(
    Interval.isWrap32(retGt),
    true,
    'refineCmp(acc > 0) must not delete wrap32 on unboundedIv',
  );
  assert.equal(
    Interval.isWrap32(retLt),
    true,
    'refineCmp(acc < 10) must not delete wrap32 on unboundedIv',
  );
});
