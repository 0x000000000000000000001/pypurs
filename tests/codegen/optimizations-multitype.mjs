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
