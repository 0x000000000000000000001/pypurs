// Regression tests for differential-fuzzing findings (RC-S1, RC-Y1..Y4, setExitCode)
// and general optimizations (Data.Array.ST.Partial, RefScalarize, Int32Range loop bounds).
// Verifies generated Python code properties AND exact runtime parity against official
// `purs` JS across Python 3.12+, modular, bundle, and --dev modes.
import assert from 'node:assert/strict';
import { execFileSync, spawnSync } from 'node:child_process';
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

const DEPS = [
  'arrays',
  'console',
  'effect',
  'either',
  'enums',
  'foldable-traversable',
  'integers',
  'maybe',
  'newtype',
  'node-process',
  'numbers',
  'partial',
  'prelude',
  'st',
  'strings',
  'tailrec',
  'transformers',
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
  sharedDir = fs.mkdtempSync(path.join(os.tmpdir(), 'pypurs-diff-regressions-'));
  fs.mkdirSync(path.join(sharedDir, 'src'), { recursive: true });
  const depsYaml = DEPS.map((d) => `    - ${d}`).join('\n');
  const extraYaml = buildWorkspaceExtraPackagesYaml();
  fs.writeFileSync(
    path.join(sharedDir, 'spago.yaml'),
    `package:
  name: diff-fuzz-regressions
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

function writeSources(files) {
  const srcDir = path.join(sharedDir, 'src');
  fs.rmSync(srcDir, { recursive: true, force: true });
  fs.mkdirSync(srcDir, { recursive: true });
  for (const [rel, content] of Object.entries(files)) {
    const full = path.join(srcDir, rel);
    fs.mkdirSync(path.dirname(full), { recursive: true });
    fs.writeFileSync(full, content);
  }
}

function cleanUserModules(baseOut) {
  for (const mod of ['Main', 'FuzzC2MtlDefs', 'FuzzC2MtlRun']) {
    fs.rmSync(path.join(sharedDir, baseOut, mod), { recursive: true, force: true });
    fs.rmSync(path.join(sharedDir, baseOut, '_ps', `m_${mod}.py`), { force: true });
    fs.rmSync(path.join(sharedDir, baseOut, '_ps', `f_${mod}.py`), { force: true });
  }
}

function runPursOracle() {
  cleanUserModules('output-js');
  const spagoBin = path.join(root, 'node_modules/.bin/spago');
  const pursDir = path.dirname(officialPurs);
  const jsEnv = {
    ...ensureSpagoEnv(root),
    PATH: `${pursDir}:${path.join(root, 'node_modules/.bin')}:${process.env.PATH || ''}`,
  };
  execFileSync(spagoBin, ['build', '--output', 'output-js'], {
    cwd: sharedDir,
    env: jsEnv,
    stdio: 'pipe',
  });
  const mainJs = path.join(sharedDir, 'output-js', 'Main', 'index.js');
  const res = spawnSync(
    process.execPath,
    ['-e', `import(${JSON.stringify('file://' + mainJs)}).then(m => m.main())`],
    { cwd: sharedDir, encoding: 'utf8' },
  );
  return { status: res.status, stdout: res.stdout, stderr: res.stderr };
}

function compileAndRun(_caseName, { mode = 'release', bundle = true }) {
  const outName = mode === 'dev' ? 'output-dev' : 'output-rel';
  const outDir = path.join(sharedDir, outName);
  cleanUserModules(outName);
  const args = [
    '--stack-size=4096',
    jsBin,
    '--spago',
    '--main',
    'Main',
    '--output',
    outDir,
    '--quiet',
  ];
  if (mode === 'dev') args.push('--dev');
  if (bundle) args.push('--bundle');
  execFileSync(process.execPath, args, {
    cwd: sharedDir,
    env: ensureSpagoEnv(root),
    encoding: 'utf8',
  });

  const results = [];
  const entries = bundle ? ['Main/main.py', 'Main/main.bundle.py'] : ['Main/main.py'];
  for (const py of pythons) {
    for (const entry of entries) {
      const res = spawnSync(py, [path.join(outDir, entry)], {
        cwd: sharedDir,
        encoding: 'utf8',
      });
      results.push({ py, entry, status: res.status, stdout: res.stdout, stderr: res.stderr });
    }
  }
  return { outDir, results };
}

test('RC-S1: floatCommonBranchAbs preserves binder ident across single-module and 3-module MTL', () => {
  // 1a. Single-module distinct-binder repro
  writeSources({
    'Main.purs': `module Main where

import Effect (Effect)
import Effect.Console (log)
import Prelude

main :: Effect Unit
main = do
  let fns = map (\\x -> if mod x 2 == 0 then (\\alpha -> alpha * 3 + x) else (\\beta -> beta * 2 + x)) [2, 3]
  log (show (map (\\g -> g 10) fns))
`,
  });
  const oracle1 = runPursOracle('rc-s1-single');
  assert.equal(oracle1.status, 0, oracle1.stderr);
  for (const mode of ['dev', 'release']) {
    const { results } = compileAndRun('rc-s1-single', { mode });
    for (const r of results) {
      assert.equal(r.status, 0, `rc-s1-single --${mode} ${r.py} ${r.entry}: ${r.stderr}`);
      assert.equal(r.stdout, oracle1.stdout);
    }
  }

  // 1b. 3-module MTL repro (exact runtime-crash-081cac31 pattern)
  writeSources({
    'FuzzC2MtlDefs.purs': `module FuzzC2MtlDefs where

import Prelude
import Control.Monad.Except.Trans (ExceptT, catchError, runExceptT, throwError)
import Control.Monad.Reader.Trans (ReaderT, ask, local, runReaderT)
import Control.Monad.State.Trans (StateT, get, put, runStateT)
import Data.Either (Either)
import Data.Identity (Identity(..))
import Data.Newtype (unwrap)
import Data.Tuple (Tuple)

type Env = { mul :: Int, bias :: Int }
type Stack a = ReaderT Env (StateT Int (ExceptT String Identity)) a

runStack :: forall a. Env -> Int -> Stack a -> Either String (Tuple a Int)
runStack env s0 m = unwrap (runExceptT (runStateT (runReaderT m env) s0))

stepVal :: Int -> Stack Int
stepVal x = do
  e <- ask
  s <- get
  let next = s + x * e.mul + e.bias
  if next > 50 then throwError ("hi:" <> show next)
  else do
    put next
    pure next

withMul :: forall a. Int -> Stack a -> Stack a
withMul factor = local (\\r -> r { mul = r.mul * factor })

recover :: forall a. Stack a -> (String -> Stack a) -> Stack a
recover = catchError
`,
    'FuzzC2MtlRun.purs': `module FuzzC2MtlRun where

import Prelude
import Data.Either (Either(..))
import Data.Traversable (traverse)
import Data.Tuple (Tuple(..))
import FuzzC2MtlDefs (recover, runStack, stepVal, withMul)

execAll :: Int -> Array Int -> String
execAll mul xs =
  let prog = traverse (\\x -> recover (if mod x 2 == 0 then withMul 2 (stepVal x) else stepVal x) (\\_ -> pure (-1))) xs
  in case runStack { mul, bias: 1 } 0 prog of
    Left e -> "L:" <> e
    Right (Tuple ys s) -> "R:" <> show ys <> ":" <> show s
`,
    'Main.purs': `module Main where

import Effect (Effect)
import Effect.Console (log)
import FuzzC2MtlRun as M2MtlRun
import Prelude

main :: Effect Unit
main = do
  log (M2MtlRun.execAll 3 [2, 3, 4])
`,
  });
  const oracle2 = runPursOracle('rc-s1-mtl');
  assert.equal(oracle2.status, 0, oracle2.stderr);
  for (const mode of ['dev', 'release']) {
    const { outDir, results } = compileAndRun('rc-s1-mtl', { mode });
    for (const r of results) {
      assert.equal(r.status, 0, `rc-s1-mtl --${mode} ${r.py} ${r.entry}: ${r.stderr}`);
      assert.equal(r.stdout, oracle2.stdout);
    }
    if (mode === 'release') {
      const gen = fs.readFileSync(path.join(outDir, '_ps', 'm_FuzzC2MtlRun.py'), 'utf8');
      assert.ok(!gen.includes('x_9'), 'Must not emit unbound renamed ident x_9');
    }
  }
});

test('RC-Y1, RC-Y2, RC-Y3, RC-Y4: lone surrogates, Number.pow, String.trim BOM, and div Int32', () => {
  // RC-Y1: lone UTF-16 surrogates in Effect.Console.log match Node U+FFFD in both --dev and --release
  writeSources({
    'Main.purs': `module Main where

import Data.Enum (fromEnum)
import Data.String.CodePoints as CP
import Data.String.CodeUnits as CU
import Effect (Effect)
import Effect.Console (log)
import Prelude

probe :: String -> String
probe s =
  show (CU.length s) <> "|" <> show (CP.length s) <> "|" <> show (CU.take 2 s)
    <> "|" <> show (CU.drop 1 s) <> "|" <> show (CU.take 1 s)
    <> "|" <> show (map fromEnum (CP.toCodePointArray s))

main :: Effect Unit
main = log (probe "\\x01F600")
`,
  });
  const oracleY1 = runPursOracle('rc-y1');
  assert.equal(oracleY1.status, 0, oracleY1.stderr);
  for (const mode of ['dev', 'release']) {
    const { results } = compileAndRun('rc-y1', { mode });
    for (const r of results) {
      assert.equal(r.status, 0, `rc-y1 --${mode} ${r.py} ${r.entry}: ${r.stderr}`);
      assert.equal(r.stdout, oracleY1.stdout);
    }
  }

  // RC-Y2 + RC-Y3: Data.Number.pow ECMAScript edge matrix + Data.String.Common.trim BOM/ECMA whitespace
  writeSources({
    'Main.purs': `module Main where

import Data.Number as Num
import Data.String.Common as SCommon
import Effect (Effect)
import Effect.Console (log)
import Prelude

fmt :: Number -> String
fmt x =
  if Num.isNaN x then "NaN"
  else if x == 0.0 then (if (1.0 / x) < 0.0 then "-0.0" else "+0.0")
  else if not (Num.isFinite x) then (if x < 0.0 then "-Inf" else "+Inf")
  else show x

main :: Effect Unit
main = do
  let powRes =
        [ fmt (Num.pow (-0.0) (-1.0))
        , fmt (Num.pow 0.0 (-1.0))
        , fmt (Num.pow (-0.0) (-2.0))
        , fmt (Num.pow (-0.0) 3.0)
        , fmt (Num.pow (-0.0) 2.0)
        , fmt (Num.pow (-Num.infinity) 3.0)
        , fmt (Num.pow (-Num.infinity) (-3.0))
        , fmt (Num.pow 1.0 Num.nan)
        , fmt (Num.pow (-1.0) Num.infinity)
        , fmt (Num.pow (-2.0) 0.5)
        ]
  let trimRes =
        [ SCommon.trim "\\x00FEFFhi\\x00FEFF"
        , SCommon.trim "\\x0000A0\\x002003ok\\x003000"
        , SCommon.trim "\\t\\n\\x00000B\\x00000C\\r mid \\x002028\\x002029"
        , SCommon.trim "\\x00001Ckeep\\x000085"
        ]
  log (show powRes <> "|" <> show trimRes)
`,
  });
  const oracleY23 = runPursOracle('rc-y23');
  assert.equal(oracleY23.status, 0, oracleY23.stderr);
  const { outDir: outY23, results: resY23 } = compileAndRun('rc-y23', { mode: 'release' });
  const mainY23 = fs.readFileSync(path.join(outY23, '_ps', 'm_Main.py'), 'utf8');
  assert.ok(mainY23.includes('_rt.num_pow('), 'Expected _rt.num_pow intrinsic in m_Main.py');
  assert.ok(mainY23.includes('.strip('), 'Expected str.strip(ECMA_WS) intrinsic in m_Main.py');
  for (const r of resY23) {
    assert.equal(r.status, 0, `rc-y23 ${r.py} ${r.entry}: ${r.stderr}`);
    assert.equal(r.stdout, oracleY23.stdout);
  }

  // RC-Y4: div (bottom :: Int) (-1) consistently preserves signed 32-bit Int invariant in dev & release
  writeSources({
    'Main.purs': `module Main where

import Effect (Effect)
import Effect.Console (log)
import Prelude

ops :: Int -> Int -> String
ops x y = show (div x y) <> "|" <> show (mod x y)

main :: Effect Unit
main = log (ops (bottom :: Int) (-1))
`,
  });
  for (const mode of ['dev', 'release']) {
    const { results } = compileAndRun('rc-y4', { mode });
    for (const r of results) {
      assert.equal(r.status, 0, `rc-y4 --${mode} ${r.py} ${r.entry}: ${r.stderr}`);
      assert.equal(r.stdout, '-2147483648|0\n');
    }
  }
});

test('Node.Process.setExitCode propagates non-zero and reset-to-zero exit codes on normal return', () => {
  writeSources({
    'Main.purs': `module Main where

import Effect (Effect)
import Node.Process as Process
import Prelude

main :: Effect Unit
main = Process.setExitCode 2
`,
  });
  const oracleExit = runPursOracle('exit-code-2');
  assert.equal(oracleExit.status, 2);
  for (const mode of ['dev', 'release']) {
    const { results } = compileAndRun('exit-code-2', { mode });
    for (const r of results) {
      assert.equal(r.status, 2, `exit-code-2 --${mode} ${r.py} ${r.entry} got rc=${r.status}`);
    }
  }

  writeSources({
    'Main.purs': `module Main where

import Effect (Effect)
import Node.Process as Process
import Prelude

main :: Effect Unit
main = do
  Process.setExitCode 3
  Process.setExitCode 0
`,
  });
  const oracleReset = runPursOracle('exit-code-reset');
  assert.equal(oracleReset.status, 0);
  for (const mode of ['dev', 'release']) {
    const { results } = compileAndRun('exit-code-reset', { mode });
    for (const r of results) {
      assert.equal(r.status, 0, `exit-code-reset --${mode} ${r.py} ${r.entry} got rc=${r.status}`);
    }
  }
});

test('General perf: ST.Partial direct indexing, RefScalarize multi-type + escaping, and Int32Range loop bounds', () => {
  writeSources({
    'Main.purs': `module Main where

import Control.Monad.ST (ST)
import Control.Monad.ST as ST
import Control.Monad.ST.Ref as STRef
import Data.Array as Array
import Data.Array.ST as STArray
import Data.Array.ST.Partial as STPartial
import Data.Maybe (Maybe(..))
import Data.Number as Num
import Effect (Effect)
import Effect.Console (log)
import Partial.Unsafe (unsafePartial)
import Prelude

newtype Meter = Meter Number
derive newtype instance Show Meter

data Item = IInt Int | IStr String
instance Show Item where
  show (IInt n) = "I:" <> show n
  show (IStr s) = "S:" <> s

swapPoly :: forall h a. Int -> Int -> STArray.STArray h a -> ST h Unit
swapPoly i j arr = unsafePartial do
  vi <- STPartial.peek i arr
  vj <- STPartial.peek j arr
  STPartial.poke i vj arr
  STPartial.poke j vi arr

testPartialMultiType :: String
testPartialMultiType = ST.run do
  ai <- STArray.thaw [1, 2, 3]
  swapPoly 0 2 ai
  an <- STArray.thaw [(-0.0), 1.5, 2.5]
  swapPoly 0 2 an
  as <- STArray.thaw ["a", "b"]
  swapPoly 0 1 as
  ab <- STArray.thaw [true, false]
  swapPoly 0 1 ab
  ar <- STArray.thaw [{ k: 1, tag: "x" }, { k: 2, tag: "y" }]
  swapPoly 0 1 ar
  ad <- STArray.thaw [IInt 4, IStr "ok"]
  swapPoly 0 1 ad
  aw <- STArray.thaw [Meter 0.25, Meter 0.75]
  swapPoly 0 1 aw
  -- Aliasing test: mutate through alias between peeks
  al <- STArray.thaw [10, 20, 30]
  let al2 = al
  aliasRes <- unsafePartial do
    b <- STPartial.peek 1 al
    STPartial.poke 1 99 al2
    a <- STPartial.peek 1 al
    pure (show b <> "," <> show a)
  fi <- STArray.unsafeFreeze ai
  fn <- STArray.unsafeFreeze an
  fs <- STArray.unsafeFreeze as
  fb <- STArray.unsafeFreeze ab
  fr <- STArray.unsafeFreeze ar
  fd <- STArray.unsafeFreeze ad
  fw <- STArray.unsafeFreeze aw
  let nz = case Array.index fn 2 of
        Just z -> z == 0.0 && (1.0 / z) < 0.0
        Nothing -> false
  pure (show fi <> "|" <> show nz <> "|" <> show fs <> "|" <> show fb <> "|" <> show fr <> "|" <> show fd <> "|" <> show fw <> "|" <> aliasRes)

-- Non-escaping multi-type STRefs should scalarize cleanly
scalarMultiRef :: Int -> String
scalarMultiRef n = ST.run do
  iRef <- STRef.new 0
  fRef <- STRef.new 0.5
  sRef <- STRef.new "p"
  bRef <- STRef.new false
  rRef <- STRef.new { c: 0, label: "z" }
  dRef <- STRef.new (IInt 1)
  wRef <- STRef.new (Meter 1.0)
  ST.for 0 n \\i -> do
    cur <- STRef.read iRef
    void (STRef.write (cur + 1) iRef)
    fc <- STRef.read fRef
    void (STRef.write (fc + 0.25) fRef)
    sc <- STRef.read sRef
    void (STRef.write (sc <> "x") sRef)
    bc <- STRef.read bRef
    void (STRef.write (not bc) bRef)
    rc <- STRef.read rRef
    void (STRef.write (rc { c = rc.c + i }) rRef)
    void (STRef.write (if mod i 2 == 0 then IInt i else IStr "odd") dRef)
    Meter m <- STRef.read wRef
    void (STRef.write (Meter (m + 0.5)) wRef)
  iOut <- STRef.read iRef
  fOut <- STRef.read fRef
  sOut <- STRef.read sRef
  bOut <- STRef.read bRef
  rOut <- STRef.read rRef
  dOut <- STRef.read dRef
  wOut <- STRef.read wRef
  pure (show iOut <> "," <> show fOut <> "," <> sOut <> "," <> show bOut <> "," <> show rOut <> "," <> show dOut <> "," <> show wOut)

-- Escaping STRef captured by multiple returned closures AND stored in array must NOT be scalarized
makeCounter :: forall h. Int -> ST h { inc :: Int -> ST h Unit, read :: ST h Int }
makeCounter init = do
  r <- STRef.new init
  pure
    { inc: \\d -> do
        v <- STRef.read r
        void (STRef.write (v + d) r)
    , read: STRef.read r
    }

escapingRefTest :: Int
escapingRefTest = ST.run do
  c <- makeCounter 1
  c.inc 10
  c.inc 5
  a <- c.read
  r2 <- STRef.new 100
  let pair = [r2, r2]
  void (ST.foreach pair \\ref -> do
    v <- STRef.read ref
    void (STRef.write (v + 7) ref))
  b <- STRef.read r2
  pure (a + b)

-- Bounded ST.while counter loop: Int32Range should elide wrap32 on counter increments
-- while still wrapping genuine 32-bit overflow!
boundedScan :: Array Int -> Int -> Int -> Int
boundedScan xs limit pos = ST.run do
  let n = Array.length xs
  let maxLen = min 258 (n - pos)
  if maxLen <= 0 then pure 0
  else do
    stepsRef <- STRef.new 0
    stopRef <- STRef.new false
    accRef <- STRef.new 0
    ST.while (do
      stop <- STRef.read stopRef
      if stop then pure false
      else do
        st <- STRef.read stepsRef
        pure (st < limit)
    ) do
      mRef <- STRef.new 0
      ST.while (do
        ml <- STRef.read mRef
        if ml < maxLen then pure (ml < 10)
        else pure false
      ) do
        ml <- STRef.read mRef
        void (STRef.write (ml + 1) mRef)
      m <- STRef.read mRef
      a <- STRef.read accRef
      void (STRef.write (a + m) accRef)
      st <- STRef.read stepsRef
      void (STRef.write (st + 1) stepsRef)
    STRef.read accRef

overflowCheck :: Int -> Int
overflowCheck x = ST.run do
  r <- STRef.new x
  ST.for 0 3 \\_ -> do
    v <- STRef.read r
    void (STRef.write (v + 1) r)
  STRef.read r

floatCmpCheck :: Number -> Boolean
floatCmpCheck x = x < 5.0 && (x + 0.5) > 4.9

main :: Effect Unit
main = do
  log testPartialMultiType
  log (scalarMultiRef 4)
  log (show escapingRefTest)
  log (show (boundedScan (Array.replicate 20 1) 5 0))
  log (show (overflowCheck (top :: Int)) <> "|" <> show (floatCmpCheck 4.5) <> "|" <> show (Num.isNaN (Num.nan + 1.0)))
`,
  });

  const oracle = runPursOracle('perf-multitype');
  assert.equal(oracle.status, 0, oracle.stderr);

  for (const mode of ['dev', 'release']) {
    const { outDir, results } = compileAndRun('perf-multitype', { mode });
    for (const r of results) {
      assert.equal(r.status, 0, `perf-multitype --${mode} ${r.py} ${r.entry}: ${r.stderr}`);
      assert.equal(r.stdout, oracle.stdout);
    }
    if (mode === 'release') {
      const code = fs.readFileSync(path.join(outDir, '_ps', 'm_Main.py'), 'utf8');
      // 1. ST.Partial.peek/poke direct indexing
      const swapFn = sliceFn(code, 'swapPoly_e');
      assert.ok(swapFn.includes('(arr)[i]'), 'swapPoly_e must use direct list indexing');
      assert.ok(!code.includes('peekImpl'), 'No peekImpl calls should remain');
      assert.ok(!code.includes('pokeImpl'), 'No pokeImpl calls should remain');

      // 2. RefScalarize fires on scalarMultiRef across all 7 types, but preserves _rt.Ref in escapingRefTest
      const scalarFn = sliceFn(code, 'scalarMultiRef');
      assert.ok(
        !scalarFn.includes('_rt.Ref('),
        `scalarMultiRef should scalarize all 7 STRefs:\n${scalarFn}`,
      );
      assert.ok(
        code.includes('_rt.Ref('),
        'escapingRefTest must preserve _rt.Ref for escaping/aliased refs',
      );

      // 3. Int32Range elides 32-bit wrap on bounded ST.while loop counters mRef and stepsRef
      const scanFn = sliceFn(code, 'boundedScan_u');
      assert.ok(
        !scanFn.includes('_rt.Ref('),
        `boundedScan_u should scalarize local STRefs:\n${scanFn}`,
      );
      assert.ok(
        /mRef = \(ml \+ 1\)/.test(scanFn) || /mRef = \(mRef \+ 1\)/.test(scanFn),
        `Expected unwrapped mRef increment in boundedScan_u:\n${scanFn}`,
      );
      assert.ok(
        /stepsRef = \(st \+ 1\)/.test(scanFn) || /stepsRef = \(stepsRef \+ 1\)/.test(scanFn),
        `Expected unwrapped stepsRef increment in boundedScan_u:\n${scanFn}`,
      );
    }
  }
});

test('Int32Range soundness: optIfStmt post-branch flow, wrap32 overflow/underflow, and multi-type parity', () => {
  writeSources({
    'Main.purs': `module Main where

import Control.Monad.Rec.Class (Step(..))
import Control.Monad.ST as ST
import Control.Monad.ST.Ref as STRef
import Data.Int.Bits ((.&.), (.|.), (.^.), complement, shl, shr, zshr)
import Data.Number as Num
import Effect (Effect)
import Effect.Console (log)
import Partial.Unsafe (unsafePartial)
import Prelude

newtype WrappedInt = WrappedInt Int
derive newtype instance Show WrappedInt

data Tagged = TInt Int | TNum Number | TRec { a :: Int, b :: Number, s :: String }
instance Show Tagged where
  show (TInt n) = "I:" <> show n
  show (TNum x) = "N:" <> show x
  show (TRec r) = "R:" <> show r.a <> "," <> show r.b <> "," <> r.s

-- P0 #1: Int32Range.optIfStmt + RefScalarize on inlined tailRecM/STRef
-- (else exits via Done 0 while then updates r = 2147483647 before loop reads r + 1)
ifExitElseMutThen :: Boolean -> Int
ifExitElseMutThen cond = ST.run do
  r <- STRef.new 0
  sr <- STRef.new =<<
    if cond then do
      _ <- STRef.write 2147483647 r
      pure (Loop 1)
    else pure (Done 0)
  ST.while ((\\s -> case s of
      Loop _ -> true
      _ -> false) <$> STRef.read sr) do
    STRef.read sr >>= case _ of
      Loop st -> do
        e <-
          if st == 99 then pure (Loop 2)
          else do
            v <- STRef.read r
            pure (Done (v + 1))
        _ <- STRef.write e sr
        pure unit
      Done _ -> pure unit
  unsafePartial (case _ of Done b -> b) <$> STRef.read sr

-- P0 #1 symmetric: then exits via Done 0 while else updates r = 2147483647
ifExitThenMutElse :: Boolean -> Int
ifExitThenMutElse cond = ST.run do
  r <- STRef.new 0
  sr <- STRef.new =<<
    if cond then pure (Done 0)
    else do
      _ <- STRef.write 2147483647 r
      pure (Loop 1)
  ST.while ((\\s -> case s of
      Loop _ -> true
      _ -> false) <$> STRef.read sr) do
    STRef.read sr >>= case _ of
      Loop st -> do
        e <-
          if st == 99 then pure (Loop 2)
          else do
            v <- STRef.read r
            pure (Done (v + 1))
        _ <- STRef.write e sr
        pure unit
      Done _ -> pure unit
  unsafePartial (case _ of Done b -> b) <$> STRef.read sr

-- P0 #1 underflow variant: then sets r = -2147483648, loop computes v - 1
ifExitElseUnderflow :: Boolean -> Int
ifExitElseUnderflow cond = ST.run do
  r <- STRef.new 0
  sr <- STRef.new =<<
    if cond then do
      _ <- STRef.write (-2147483648) r
      pure (Loop 1)
    else pure (Done 0)
  ST.while ((\\s -> case s of
      Loop _ -> true
      _ -> false) <$> STRef.read sr) do
    STRef.read sr >>= case _ of
      Loop st -> do
        e <-
          if st == 99 then pure (Loop 2)
          else do
            v <- STRef.read r
            pure (Done (v - 1))
        _ <- STRef.write e sr
        pure unit
      Done _ -> pure unit
  unsafePartial (case _ of Done b -> b) <$> STRef.read sr

-- P0 #2a: wrap32 overflow straddling i32Max without if
noIfWrapOverflow :: Int -> String
noIfWrapOverflow k =
  let y = 2147483640 + mod k 10
  in show y <> "|" <> show (y - 5)

-- P0 #2b: wrap32 overflow straddling i32Max inside if branch
ifWrapOverflow :: Int -> String
ifWrapOverflow x =
  if x >= 2147483640 then
    let y = x + 5
    in show y <> "|" <> show (y - 10)
  else "0"

-- P0 #2c: wrap32 underflow straddling i32Min inside if branch
ifWrapUnderflow :: Int -> String
ifWrapUnderflow x =
  if x <= -2147483640 then
    let y = x - 5
    in show y <> "|" <> show (y + 10)
  else "0"

-- P0 #2d: wrap32 underflow straddling i32Min without if
noIfWrapUnderflow :: Int -> String
noIfWrapUnderflow k =
  let y = (-2147483640) - mod k 10
  in show y <> "|" <> show (y + 5)

-- P0 #2e: single-expression nested wrap32 + chained double wraparound
nestedAndChained :: Int -> String
nestedAndChained k =
  let
    a = (2147483640 + mod k 10) - 5
    b = ((-2147483640) - mod k 10) + 5
    y = 2147483640 + mod k 10
    z = y - 5
    w = z + 10
  in
    show a <> "," <> show b <> "," <> show w

-- P1 end-to-end: hoisted additive count loop + bitwise/shift/mul/div boundaries
addLoop :: Int -> Int -> Int
addLoop n step = go n 0
  where
  go i acc = if i <= 0 then acc else go (i - 1) (acc + step)

bitwiseAndLoop :: Int -> String
bitwiseAndLoop x =
  let
    s = addLoop 100000 50000
    a = (s .|. 1) + (s .^. 3) + (s .&. x)
    b = (shr s 1) + (zshr s 1) + (shl (s .&. 15) 28) + complement s
  in
    show s <> "|" <> show a <> "|" <> show b

-- Multi-type + IEEE-754 companion check (ensuring zero unintended interference)
multiTypeCheck :: Int -> String
multiTypeCheck k =
  let
    wi = WrappedInt ((2147483640 + mod k 10) - 5)
    nz = -0.0
    isNegZero = nz == 0.0 && (1.0 / nz) < 0.0
    nonAssocA = (1.0e16 + 1.0) - 1.0e16
    nonAssocB = 1.0e16 + (1.0 - 1.0e16)
    items =
      [ TInt ((2147483640 + mod k 10) - 5)
      , TNum (if Num.isNaN (Num.nan + 1.0) then 0.5 else -1.0)
      , TRec { a: ifExitElseMutThen true, b: nonAssocA + nonAssocB, s: show isNegZero <> ":" <> show (Num.isFinite Num.infinity) }
      ]
  in
    show wi <> "|" <> show items

main :: Effect Unit
main = do
  log ("P0-1: " <> show [ifExitElseMutThen true, ifExitElseMutThen false])
  log ("P0-1s: " <> show [ifExitThenMutElse false, ifExitThenMutElse true])
  log ("P0-1u: " <> show [ifExitElseUnderflow true, ifExitElseUnderflow false])
  log ("P0-2a: " <> show (map noIfWrapOverflow [0, 7, 8, 9]))
  log ("P0-2b: " <> show (map ifWrapOverflow [2147483639, 2147483642, 2147483644, 2147483647]))
  log ("P0-2c: " <> show (map ifWrapUnderflow [-2147483639, -2147483643, -2147483644, -2147483648]))
  log ("P0-2d: " <> show (map noIfWrapUnderflow [0, 7, 8, 9]))
  log ("P0-2e: " <> show (map nestedAndChained [7, 8, 9]))
  log ("P1-bw: " <> bitwiseAndLoop (-1))
  log ("MT: " <> multiTypeCheck 8)
`,
  });

  const oracle = runPursOracle('int32range-soundness');
  assert.equal(oracle.status, 0, oracle.stderr);

  for (const mode of ['dev', 'release']) {
    const { outDir, results } = compileAndRun('int32range-soundness', { mode });
    for (const r of results) {
      assert.equal(r.status, 0, `int32range-soundness --${mode} ${r.py} ${r.entry}: ${r.stderr}`);
      assert.equal(r.stdout, oracle.stdout);
    }
    if (mode === 'release') {
      const code = fs.readFileSync(path.join(outDir, '_ps', 'm_Main.py'), 'utf8');
      // Verify RefScalarize fired on ifExitElseMutThen AND wrap32 was preserved on v + 1
      const fn1 = sliceFn(code, 'ifExitElseMutThen');
      assert.ok(!fn1.includes('_rt.Ref('), `Expected RefScalarize in ifExitElseMutThen:\n${fn1}`);
      assert.ok(
        fn1.includes('0x80000000'),
        `Expected wrap32 preserved in ifExitElseMutThen:\n${fn1}`,
      );
      // Verify wrap32 was preserved after straddling overflow in noIfWrapOverflow
      const fn2 = sliceFn(code, 'noIfWrapOverflow');
      assert.ok(
        fn2.includes('0x80000000'),
        `Expected wrap32 preserved in noIfWrapOverflow:\n${fn2}`,
      );
    }
  }
});
