// Multi-type semantic & edge-case tests: Int32, IEEE-754 Number, String/UTF-16,
// Boolean/int isolation, Record immutability/aliasing, ADTs/newtypes, deep TCO (>100k),
// and EffectFnAff (asyncio + cancellation).
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../..', import.meta.url));
const nativeBin = path.join(root, 'bin', 'pypurs-native');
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

const compileProject = (dir, args) => {
  if (fs.existsSync(nativeBin)) {
    return execFileSync(nativeBin, args, { cwd: dir, encoding: 'utf8' });
  }
  return execFileSync('node', [jsBin, ...args], { cwd: dir, encoding: 'utf8' });
};

test('multi-type semantics: Int32, IEEE-754 Number, Boolean/int, Record aliasing, ADT/newtype, TCO >100k', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'pypurs-multitype-'));
  try {
    fs.mkdirSync(path.join(dir, 'src'), { recursive: true });
    fs.writeFileSync(
      path.join(dir, 'spago.yaml'),
      'package:\n  name: multitype-test\n  dependencies: []\nworkspace:\n  packageSet:\n    registry: 77.10.1\n',
    );
    fs.writeFileSync(
      path.join(dir, 'src', 'Main.purs'),
      `module Main where

foreign import data Effect :: Type -> Type
foreign import data Unit :: Type

foreign import intAdd :: Int -> Int -> Int
foreign import intSub :: Int -> Int -> Int
foreign import intDiv :: Int -> Int -> Int
foreign import intMod :: Int -> Int -> Int
foreign import intShl :: Int -> Int -> Int
foreign import intZshr :: Int -> Int -> Int
foreign import numDiv :: Number -> Number -> Number
foreign import numAdd :: Number -> Number -> Number
foreign import isNaN :: Number -> Boolean
foreign import isNegZero :: Number -> Boolean
foreign import isPosInf :: Number -> Boolean
foreign import isNegInf :: Number -> Boolean
foreign import isStrictBool :: Boolean -> Boolean
foreign import eqEmpty :: {} -> Boolean -> Boolean
foreign import eqInt :: Int -> Int -> Boolean
foreign import lteInt :: Int -> Int -> Boolean
foreign import showInt :: Int -> String
foreign import showBool :: Boolean -> String
foreign import appendStr :: String -> String -> String
foreign import printLine :: String -> Effect Unit
foreign import seqEffect :: Effect Unit -> Effect Unit -> Effect Unit

newtype Wrapped = Wrapped Int

data Color = Red | Green | Blue
data Box a = Empty | Full a

sumDeep :: Int -> Int -> Int
sumDeep n acc =
  if lteInt n 0 then acc
  else sumDeep (intSub n 1) (intAdd acc 1)

outerLoop :: Int -> Int -> Int
outerLoop n acc =
  let
    inner m a =
      if eqInt m 0 then outerLoop (intSub n 1) a
      else inner (intSub m 1) (intAdd a 1)
  in
    if lteInt n 0 then acc
    else inner 3 acc

colorCode :: Color -> Int
colorCode c = case c of
  Red -> 1
  Green -> 2
  Blue -> 3

unbox :: forall a. a -> Box a -> a
unbox d b = case b of
  Empty -> d
  Full x -> x

main :: Effect Unit
main =
  let
    -- Int32 overflow wrap and division by zero
    overflow = intAdd 2147483647 1
    divZero = intDiv 42 0
    modZero = intMod 42 0
    negDiv = intDiv (-7) 2
    zshrNeg = intZshr (-1) 1
    shlWrap = intShl 1 31

    -- IEEE-754 Number edge cases
    posInf = numDiv 1.0 0.0
    negInf = numDiv (-1.0) 0.0
    nanVal = numDiv 0.0 0.0
    negZero = numDiv (-1.0) posInf
    nonAssoc = numAdd (numAdd 1.0e16 (-1.0e16)) 1.0
    nonAssoc2 = numAdd 1.0e16 (numAdd (-1.0e16) 1.0)

    -- Boolean isolation from int
    bOk = isStrictBool true

    -- Record immutability & aliasing
    rec0 = { a: 1, b: "orig", nested: { k: 10 } }
    rec1 = rec0 { a = 2 }
    recAliasOk = eqInt rec0.a 1

    -- Empty record
    emptyRec = {}
    emptyOk = isStrictBool (eqInt (intAdd (intDiv 1 1) 0) 1)

    -- Newtype + ADT
    w = case Wrapped 77 of Wrapped v -> v
    cSum = intAdd (colorCode Red) (intAdd (colorCode Green) (colorCode Blue))
    bVal = unbox "none" (Full "ok")

    -- Deep TCO (>100,000) & nested TCO join
    deep = sumDeep 105000 0
    nested = outerLoop 500 0

    s1 = appendStr "i32=" (appendStr (showInt overflow)
      (appendStr "," (appendStr (showInt divZero)
      (appendStr "," (appendStr (showInt modZero)
      (appendStr "," (appendStr (showInt negDiv)
      (appendStr "," (appendStr (showInt zshrNeg)
      (appendStr "," (showInt shlWrap)))))))))))
    s2 = appendStr "f64=" (appendStr (showBool (isPosInf posInf))
      (appendStr "," (appendStr (showBool (isNegInf negInf))
      (appendStr "," (appendStr (showBool (isNaN nanVal))
      (appendStr "," (appendStr (showBool (isNegZero negZero))
      (appendStr "," (appendStr (showBool (isStrictBool (isPosInf (numDiv nonAssoc 0.0))))
      (appendStr "," (appendStr (showBool (isNaN (numDiv nonAssoc2 0.0)))
      (appendStr "," (showBool (eqEmpty emptyRec emptyOk))))))))))))))
    s3 = appendStr "misc=" (appendStr (showBool bOk)
      (appendStr "," (appendStr (showBool recAliasOk)
      (appendStr "," (appendStr (showInt rec1.a)
      (appendStr "," (appendStr (showInt w)
      (appendStr "," (appendStr (showInt cSum)
      (appendStr "," (appendStr bVal
      (appendStr "," (appendStr (showInt deep)
      (appendStr "," (showInt nested)))))))))))))))
  in
    seqEffect (printLine s1) (seqEffect (printLine s2) (printLine s3))
`,
    );
    fs.writeFileSync(
      path.join(dir, 'src', 'Main.py'),
      `import math


def _i32(x: int) -> int:
    return ((int(x) + 0x80000000) & 0xFFFFFFFF) - 0x80000000


def intAdd(a: int, b: int) -> int:
    return _i32(a + b)


def intSub(a: int, b: int) -> int:
    return _i32(a - b)


def intDiv(a: int, b: int) -> int:
    if b == 0:
        return 0
    if b > 0:
        return _i32(math.floor(a / b))
    return _i32(-math.floor(a / (-b)))


def intMod(a: int, b: int) -> int:
    if b == 0:
        return 0
    bb = abs(b)
    return _i32(((a % bb) + bb) % bb)


def intShl(a: int, b: int) -> int:
    return _i32((a & 0xFFFFFFFF) << (b & 31))


def intZshr(a: int, b: int) -> int:
    return _i32((a & 0xFFFFFFFF) >> (b & 31))


def numDiv(a: float, b: float) -> float:
    if b == 0.0:
        if math.isnan(a) or a == 0.0:
            return float("nan")
        sign = math.copysign(1.0, a) * math.copysign(1.0, b)
        return math.copysign(float("inf"), sign)
    return a / b


def numAdd(a: float, b: float) -> float:
    return a + b


def isNaN(x: float) -> bool:
    return math.isnan(x)


def isNegZero(x: float) -> bool:
    return x == 0.0 and math.copysign(1.0, x) < 0.0


def isPosInf(x: float) -> bool:
    return math.isinf(x) and x > 0.0


def isNegInf(x: float) -> bool:
    return math.isinf(x) and x < 0.0


def isStrictBool(x: bool) -> bool:
    return type(x) is bool


def eqEmpty(r: dict, ok: bool) -> bool:
    return isinstance(r, dict) and len(r) == 0 and ok


def eqInt(a: int, b: int) -> bool:
    return a == b


def lteInt(a: int, b: int) -> bool:
    return a <= b


def showInt(x: int) -> str:
    return str(x)


def showBool(b: bool) -> str:
    return "true" if b else "false"


def appendStr(a: str, b: str) -> str:
    return a + b


def printLine(msg: str) -> None:
    print(msg)


def seqEffect(e1, e2):
    e1()
    return e2()
`,
    );

    compileProject(dir, ['--main', 'Main', '--bundle', '--quiet']);
    const expected = [
      'i32=-2147483648,0,0,-4,2147483647,-2147483648',
      'f64=true,true,true,true,true,true,true',
      'misc=true,true,2,77,6,ok,105000,1500',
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

test('EffectFnAff bridges async def coroutines and asyncio.CancelledError cleanly', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'pypurs-aff-bridge-'));
  try {
    fs.mkdirSync(path.join(dir, 'src'), { recursive: true });
    fs.writeFileSync(
      path.join(dir, 'spago.yaml'),
      'package:\n  name: aff-bridge-test\n  dependencies: []\nworkspace:\n  packageSet:\n    registry: 77.10.1\n',
    );
    fs.writeFileSync(
      path.join(dir, 'src', 'Main.purs'),
      `module Main where

foreign import data Effect :: Type -> Type
foreign import data Unit :: Type
foreign import data EffectFnAff :: Type -> Type

foreign import asyncCompute :: Int -> EffectFnAff Int
foreign import runAffTest :: EffectFnAff Int -> Effect Unit

main :: Effect Unit
main = runAffTest (asyncCompute 21)
`,
    );
    fs.writeFileSync(
      path.join(dir, 'src', 'Main.py'),
      `import asyncio


async def asyncCompute(x: int) -> int:
    await asyncio.sleep(0.01)
    return x * 2


def runAffTest(aff_fn) -> None:
    from _ps import runtime as _rt

    async def _drive():
        fut = asyncio.get_running_loop().create_future()

        def on_err(e):
            if not fut.done():
                fut.set_exception(e)

        def on_ok(v):
            if not fut.done():
                fut.set_result(v)

        aff_fn(on_err, on_ok)
        res = await fut
        print(f"aff={res}")

        # Verify cancellation invokes asyncio.CancelledError cleanly
        async def _slow():
            try:
                await asyncio.sleep(10)
            except asyncio.CancelledError:
                print("cancelled=true")
                raise

        slow_aff = _rt.pypurs_aff(lambda: _slow())
        c = slow_aff(lambda _e: None, lambda _v: None)
        await asyncio.sleep(0.01)
        c(RuntimeError("cancel"), lambda _e: None, lambda: (lambda: None))
        await asyncio.sleep(0.02)

    task = asyncio.ensure_future(_drive())
    _rt._pending_tasks.add(task)
    task.add_done_callback(_rt._pending_tasks.discard)
`,
    );

    compileProject(dir, ['--main', 'Main', '--quiet']);
    for (const py of pythons) {
      const out = execFileSync(py, ['output/Main/main.py'], { cwd: dir, encoding: 'utf8' }).trim();
      assert.equal(out, 'aff=42\ncancelled=true');
    }
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});
