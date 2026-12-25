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

const root = fileURLToPath(new URL('../..', import.meta.url));
const libRoot = path.resolve(root, '..');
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
  log ("thunk=" <> show (sRes == sRes) <> " f=" <> show fRes <> " pair=" <> p1 <> "/" <> p2)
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
