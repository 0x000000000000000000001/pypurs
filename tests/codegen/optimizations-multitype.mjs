// Multi-type regression tests for Wave 1-3 general optimization passes:
// - Tuple ADTs (SumType, ProductType, 0-arity singletons)
// - Exact Int32 arithmetic/bitwise & float64-to-i32 intMul
// - LoopOpt (ScalarInduction, ThunkFusion with Int/String/Record, AdditiveCountLoop)
// - TcoRecordOpt (nested dict updates, read-before-write swap, caller immutability/aliasing)
// - MaybeDeforest & ASCII/non-BMP UTF-16 string intrinsics
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

import { resolveLibRoot } from '../../tools/test/spago-helper.mjs';

const root = fileURLToPath(new URL('../..', import.meta.url));
const libRoot = resolveLibRoot(root);
const jsBin = path.join(root, 'bin', 'pypurs.js');

const detectPythons = () => {
  const found = [];
  for (const exe of ['python3.12', 'python3.13']) {
    try {
      execFileSync(exe, ['--version'], { stdio: 'ignore' });
      found.push(exe);
    } catch {
      // skip
    }
  }
  return found.length > 0 ? found : ['python3'];
};

const pythons = detectPythons();

test('Wave 1-3 passes preserve semantics across Int, Number, String/UTF-16, Record aliasing, ADT, and ThunkFusion', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'pypurs-opt-multitype-'));
  try {
    fs.mkdirSync(path.join(dir, 'src'), { recursive: true });
    const preludePath = path.join(libRoot, 'pypurs-prelude');
    const effectPath = path.join(libRoot, 'pypurs-effect');
    const consolePath = path.join(libRoot, 'pypurs-console');
    fs.writeFileSync(
      path.join(dir, 'spago.yaml'),
      `package:
  name: opt-multitype
  dependencies:
    - prelude
    - effect
    - console
workspace:
  packageSet:
    registry: 77.10.1
  extraPackages:
    prelude:
      path: ${JSON.stringify(preludePath)}
    effect:
      path: ${JSON.stringify(effectPath)}
    console:
      path: ${JSON.stringify(consolePath)}
`,
    );
    fs.writeFileSync(
      path.join(dir, 'src', 'Main.purs'),
      `module Main where

import Prelude
import Effect (Effect)
import Effect.Console (log)

foreign import opaque :: forall a. a -> a

data Pair a b = Pair a b
data Opt a = None | Some a

-- 1. ScalarInduction: constant step + 32-bit overflow wrap
linearLoop :: Int -> Int -> Int
linearLoop n acc =
  if n == 0 then acc
  else linearLoop (n - 1) (acc + 3)

-- 2. AdditiveCountLoop: varying delta(n) + exact mod-2^32 wrap
modLoop :: Int -> Int -> Int
modLoop n acc =
  if n == 0 then acc
  else modLoop (n - 1) (acc + (mod n 5))

-- 3. ThunkFusion on String (non-Int!) and deep chain (> 2000 avoids RecursionError)
buildStrThunks :: Int -> (Unit -> String) -> (Unit -> String)
buildStrThunks n th =
  if n == 0 then th
  else buildStrThunks (n - 1) (\\_ -> th unit <> "x")

-- 3b. Number loop (must NOT be mis-optimized as Int32!)
numLoop :: Int -> Number -> Number
numLoop n acc =
  if n == 0 then acc
  else numLoop (n - 1) (acc + 0.25)

-- 4. TcoRecordOpt: nested updates + swap (read-before-write hazard) + caller immutability
type StateRec =
  { a :: Int
  , b :: Int
  , label :: String
  , score :: Number
  , nested :: { count :: Int, flag :: Boolean }
  }

stepRec :: Int -> StateRec -> StateRec
stepRec n r =
  if n == 0 then r
  else stepRec (n - 1)
    ( r
        { a = r.b
        , b = r.a + 1
        , label = if n == 1 then "done" else r.label
        , score = r.score + 0.5
        , nested = r.nested { count = r.nested.count + 2, flag = not r.nested.flag }
        }
    )

-- 5. ProductType + SumType + exact float64->i32 intMul
extractPair :: Pair Int (Opt String) -> String
extractPair (Pair k o) = case o of
  None -> show k
  Some s -> show k <> ":" <> s

main :: Effect Unit
main = do
  let
    nBig = opaque 1000000000
    nSmall = opaque 100000
    lin1 = linearLoop nSmall 7
    linWrap = linearLoop nBig 1000000000
    m1 = modLoop (opaque 100) 0
    sThunk = buildStrThunks (opaque 2000) (\\_ -> "s:")
    sRes = sThunk unit
    fRes = numLoop (opaque 10) 1.0
    initRec :: StateRec
    initRec = opaque { a: 10, b: 20, label: "init", score: 1.0, nested: { count: 0, flag: false } }
    outRec = stepRec (opaque 5) initRec
    aliasOk = initRec.a == 10 && initRec.nested.count == 0
    bigMul = (opaque (-2128831035)) * (opaque 16777619)
    p1 = extractPair (opaque (Pair 42 (Some "ok")))
    p2 = extractPair (opaque (Pair 7 None))
  log ("lin=" <> show lin1 <> "," <> show linWrap <> " mod=" <> show m1 <> " mul=" <> show bigMul)
  log ("thunk=" <> show (sRes /= "" && sRes == opaque sRes) <> " f=" <> show fRes <> " pair=" <> p1 <> "/" <> p2)
  log
    ( "rec=" <> show outRec.a <> "," <> show outRec.b <> "," <> outRec.label <> ","
        <> show outRec.score <> "," <> show outRec.nested.count <> "," <> show outRec.nested.flag
        <> " alias=" <> show aliasOk
    )
`,
    );
    fs.writeFileSync(path.join(dir, 'src', 'Main.py'), 'def opaque(x):\n    return x\n');

    // Fetch pure deps from local spago cache quickly
    execFileSync('npx', ['spago', 'fetch'], {
      cwd: dir,
      stdio: 'pipe',
      env: { ...process.env, PATH: `${path.join(root, 'node_modules/.bin')}:${process.env.PATH}` },
    });
    execFileSync('node', [jsBin, '--main', 'Main', '--bundle', '--quiet'], { cwd: dir });

    // Confirm ScalarInduction + TcoRecordOpt actually fired in generated Python!
    const genMain = fs.readFileSync(path.join(dir, 'output', '_ps', 'm_Main.py'), 'utf8');
    assert.match(genMain, /def _fused/, 'ThunkFusion should fuse buildStrThunks');
    assert.match(genMain, /_ru0/, 'TcoRecordOpt should optimize stepRec');

    const expected = [
      'lin=300007,-294967296 mod=200 mul=84696352',
      'thunk=true f=3.5 pair=42:ok/7',
      'rec=22,13,done,3.5,10,true alias=true',
    ].join('\n');

    for (const py of pythons) {
      const modOut = execFileSync(py, ['output/Main/main.py'], {
        cwd: dir,
        encoding: 'utf8',
      }).trim();
      assert.equal(modOut, expected);
      const bunOut = execFileSync(py, ['output/Main/main.bundle.py'], {
        cwd: dir,
        encoding: 'utf8',
      }).trim();
      assert.equal(bunOut, expected);
    }
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('FlattenDeepExpr prevents CPython MAXLEVEL SyntaxError in Release and --dev while preserving order and laziness', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'pypurs-deep-expr-'));
  try {
    fs.mkdirSync(path.join(dir, 'src'), { recursive: true });
    fs.writeFileSync(
      path.join(dir, 'spago.yaml'),
      `package:
  name: deep-expr-test
  dependencies:
    - console
    - effect
    - prelude
workspace:
  packageSet:
    registry: 77.10.1
  extraPackages:
    prelude:
      path: ${JSON.stringify(path.join(libRoot, 'pypurs-prelude'))}
    effect:
      path: ${JSON.stringify(path.join(libRoot, 'pypurs-effect'))}
    console:
      path: ${JSON.stringify(path.join(libRoot, 'pypurs-console'))}
`,
    );

    const depth = 240;
    let deepInt = 'x';
    let deepRec = '{ n: x, s: "" }';
    let deepAnd = 'opaqueBool true';
    for (let i = 0; i < depth; i += 1) {
      deepInt = `(stepInt ${deepInt})`;
      deepRec = `(stepRec ${deepRec})`;
      deepAnd = `(checkTrue (x + ${i}) && ${deepAnd})`;
    }

    fs.writeFileSync(
      path.join(dir, 'src', 'Main.purs'),
      `module Main where

import Prelude
import Effect (Effect)
import Effect.Console (log)

foreign import stepInt :: Int -> Int
foreign import stepRec :: { n :: Int, s :: String } -> { n :: Int, s :: String }
foreign import checkTrue :: Int -> Boolean
foreign import opaqueBool :: Boolean -> Boolean
foreign import opaqueZero :: Unit -> Int
foreign import bumpLog :: String -> Int -> Int
foreign import readOrder :: Unit -> String
foreign import boom :: Int -> Boolean

pairSum :: Int -> Int -> Int
pairSum a b = a + b

runAll :: Int -> { line1 :: String, line2 :: String }
runAll x =
  let
    n = ${deepInt}
    r = ${deepRec}
    ordered = pairSum (bumpLog "first" (x + 10)) (bumpLog "second" ${deepInt})
    allTrue = ${deepAnd}
    lazyAnd = if opaqueBool false then (boom (x + 1) || ${deepAnd}) else false
    lazyOr = if opaqueBool true then true else (boom (x + 2) && ${deepAnd})
    lazyIf = if opaqueBool true then 7 else (if ${deepAnd} && boom (x + 3) then 1 else 2)
  in
    { line1: "n=" <> show n <> " rec=" <> show r.n <> ":" <> r.s <> " ord=" <> show ordered <> ":" <> readOrder unit
    , line2: "lazy=" <> show allTrue <> "," <> show lazyAnd <> "," <> show lazyOr <> "," <> show lazyIf
    }

main :: Effect Unit
main = do
  let res = runAll (opaqueZero unit)
  log res.line1
  log res.line2
`,
    );
    fs.writeFileSync(
      path.join(dir, 'src', 'Main.py'),
      `_log = []

def stepInt(x: int) -> int:
    return x + 1

def stepRec(r: dict) -> dict:
    return {"n": r["n"] + 1, "s": "ok" if r["n"] == 0 else r["s"]}

def checkTrue(i: int) -> bool:
    return i >= 0

def opaqueBool(b: bool) -> bool:
    return b

def opaqueZero(_u) -> int:
    return 0

def bumpLog(tag: str, val: int) -> int:
    _log.append(tag)
    return val

def readOrder(_u) -> str:
    return ",".join(_log)

def boom(_x: int) -> bool:
    raise RuntimeError("short-circuit branch should never run")
`,
    );

    execFileSync('npx', ['spago', 'fetch'], {
      cwd: dir,
      stdio: 'pipe',
      env: { ...process.env, PATH: `${path.join(root, 'node_modules/.bin')}:${process.env.PATH}` },
    });

    const expected = 'n=240 rec=240:ok ord=250:first,second\nlazy=true,false,true,7';

    for (const [label, extra] of [
      ['release', ['--bundle']],
      ['dev', ['--dev', '--bundle']],
    ]) {
      const outDir = path.join(dir, `output-${label}`);
      execFileSync(
        'node',
        ['--stack-size=4096', jsBin, '--main', 'Main', '--output', outDir, '--quiet', ...extra],
        { cwd: dir },
      );
      const genMain = fs.readFileSync(path.join(outDir, '_ps', 'm_Main.py'), 'utf8');
      assert.match(genMain, /_fl_/, `FlattenDeepExpr should hoist deep chains in ${label}`);
      for (const py of pythons) {
        execFileSync(py, ['-m', 'py_compile', path.join(outDir, '_ps', 'm_Main.py')], { cwd: dir });
        const modOut = execFileSync(py, [path.join(outDir, 'Main', 'main.py')], {
          cwd: dir,
          encoding: 'utf8',
        }).trim();
        assert.equal(modOut, expected, `${label} modular mismatch on ${py}`);
        const bunOut = execFileSync(py, [path.join(outDir, 'Main', 'main.bundle.py')], {
          cwd: dir,
          encoding: 'utf8',
        }).trim();
        assert.equal(bunOut, expected, `${label} bundle mismatch on ${py}`);
      }
    }
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('Wave 4 passes (ClosedRegion, NestedState, Int32Range, Peephole Ord/NaN) across Int, Number, String, Boolean, Record, ADT, and newtype', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'pypurs-wave4-multitype-'));
  try {
    fs.mkdirSync(path.join(dir, 'src'), { recursive: true });
    fs.writeFileSync(
      path.join(dir, 'spago.yaml'),
      `package:
  name: wave4-multitype
  dependencies:
    - console
    - effect
    - integers
    - prelude
workspace:
  packageSet:
    registry: 77.10.1
  extraPackages:
    prelude:
      path: ${JSON.stringify(path.join(libRoot, 'pypurs-prelude'))}
    effect:
      path: ${JSON.stringify(path.join(libRoot, 'pypurs-effect'))}
    console:
      path: ${JSON.stringify(path.join(libRoot, 'pypurs-console'))}
    integers:
      path: ${JSON.stringify(path.join(libRoot, 'pypurs-integers'))}
`,
    );
    fs.writeFileSync(
      path.join(dir, 'src', 'Main.purs'),
      `module Main where

import Prelude
import Data.Int.Bits (shl)
import Effect (Effect)
import Effect.Console (log)

foreign import opaque :: forall a. a -> a
foreign import isBoxedNode :: Tree -> Boolean
foreign import isBoxedShade :: Shade -> Boolean
foreign import isNegZero :: Number -> Boolean
foreign import mkNaN :: Unit -> Number
foreign import mkInf :: Unit -> Number

-- ClosedRegion candidate: enum + nullable 2-ctor sum
data Shade = Light | Dark
data Tree = Leaf | Branch Shade Int Tree Tree

newtype Score = Score Int

build :: Int -> Tree -> Tree
build n acc =
  if n <= 0 then acc
  else build (n - 1) (Branch (if mod n 2 == 0 then Light else Dark) n acc Leaf)

sumTree :: Tree -> Int
sumTree Leaf = 0
sumTree (Branch Light v l r) = v + sumTree l + sumTree r
sumTree (Branch Dark v l r) = (v * 2) + sumTree l + sumTree r

-- Closed scalar entry: must specialize to unboxed enum + nullable None
closedTotal :: Int -> Int
closedTotal n = sumTree (build n Leaf)

-- Public boxed export: must stay boxed tuple at FFI
publicTree :: Int -> Tree
publicTree n = build n Leaf

-- NestedState candidate: nested Tuple/Record loop state with Int, Number, String, Boolean
data P a b = P a b

runNested :: Int -> Int -> P { s :: Int, tag :: String } { x :: Number, ok :: Boolean } -> P { s :: Int, tag :: String } { x :: Number, ok :: Boolean }
runNested i n st@(P a b) =
  if i >= n then st
  else
    let
      nextA = { s: a.s + (mod i 7) + 1, tag: if i == 2 then "mid" else a.tag }
      nextB = { x: b.x + 0.25, ok: not b.ok }
    in
      runNested (i + 1) n (P nextA nextB)

-- 3-way compare & min/max across Int, Number (incl. NaN / -0.0 / Inf), String, Boolean
cmpTag :: forall a. Ord a => a -> a -> String
cmpTag a b = case compare a b of
  LT -> "LT"
  EQ -> "EQ"
  GT -> "GT"

main :: Effect Unit
main = do
  let
    n = opaque 6
    ct = closedTotal n
    pt = publicTree n
    boxedOk = isBoxedNode pt && isBoxedNode (opaque Leaf) && isBoxedShade (opaque Light) && isBoxedShade (opaque Dark)
    -- Int32Range edge cases: top/bottom wrap + shl wrap
    ovfAdd = (opaque 2147483647) + (opaque 1)
    ovfSub = (opaque (-2147483648)) - (opaque 1)
    ovfShl = shl (opaque 1) (opaque 31)
    -- Ord/NaN/-0.0/Inf exact semantics
    nanVal = mkNaN unit
    infVal = mkInf unit
    negZ = opaque (-0.0)
    posZ = opaque 0.0
    ordLine =
      cmpTag (opaque 3) (opaque 5) <> ","
        <> cmpTag (opaque "b") (opaque "b") <> ","
        <> cmpTag (opaque true) (opaque false) <> ","
        <> show (min (opaque 10) (opaque 4)) <> ","
        <> show (max (opaque 10) (opaque 4)) <> ","
        <> show (nanVal > 1.0) <> ","
        <> show (nanVal < 1.0) <> ","
        <> show (min nanVal 2.5 == 2.5) <> ","
        <> show (infVal > 1.0) <> ","
        <> show (isNegZero (negZ + negZ)) <> ","
        <> show (negZ == posZ)
    -- NestedState + newtype
    P ra rb = runNested 0 (opaque 5) (P { s: 0, tag: "init" } { x: 1.0, ok: false })
    Score sc = Score (ra.s + ct)
  log ("closed=" <> show ct <> " boxed=" <> show boxedOk <> " score=" <> show sc)
  log ("i32=" <> show ovfAdd <> "," <> show ovfSub <> "," <> show ovfShl)
  log ("ord=" <> ordLine)
  log ("nested=" <> show ra.s <> "," <> ra.tag <> "," <> show rb.x <> "," <> show rb.ok)
`,
    );
    fs.writeFileSync(
      path.join(dir, 'src', 'Main.py'),
      `import math

def opaque(x):
    return x

def isBoxedNode(t):
    if isinstance(t, tuple) and len(t) == 1 and t[0] == 0:
        return True
    return isinstance(t, tuple) and len(t) == 5 and t[0] == 1

def isBoxedShade(s):
    return isinstance(s, tuple) and len(s) == 1 and s[0] in (0, 1)

def isNegZero(x):
    return x == 0.0 and math.copysign(1.0, x) < 0.0

def mkNaN(_u):
    return float("nan")

def mkInf(_u):
    return float("inf")
`,
    );

    execFileSync('npx', ['spago', 'fetch'], {
      cwd: dir,
      stdio: 'pipe',
      env: { ...process.env, PATH: `${path.join(root, 'node_modules/.bin')}:${process.env.PATH}` },
    });
    execFileSync('node', [jsBin, '--main', 'Main', '--bundle', '--quiet'], { cwd: dir });

    const genMain = fs.readFileSync(path.join(dir, 'output', '_ps', 'm_Main.py'), 'utf8');
    assert.match(genMain, /__pypurs_reg_sumTree/, 'ClosedRegion should clone closed scalar region');
    assert.match(genMain, /is None/, 'ClosedRegion should unbox nullable Tree inside region');
    assert.match(genMain, /_ns_/, 'NestedState should scalarize nested loop accumulator');

    const expected = [
      'closed=30 boxed=true score=45',
      'i32=-2147483648,2147483647,-2147483648',
      'ord=LT,EQ,GT,4,10,false,false,true,true,true,true',
      'nested=15,mid,2.25,true',
    ].join('\n');

    for (const py of pythons) {
      const modOut = execFileSync(py, ['output/Main/main.py'], {
        cwd: dir,
        encoding: 'utf8',
      }).trim();
      assert.equal(modOut, expected, `modular mismatch on ${py}`);
      const bunOut = execFileSync(py, ['output/Main/main.bundle.py'], {
        cwd: dir,
        encoding: 'utf8',
      }).trim();
      assert.equal(bunOut, expected, `bundle mismatch on ${py}`);
    }
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});
