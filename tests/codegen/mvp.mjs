// End-to-end Phase 1 MVP codegen, TCO, multi-type, and idiomatic FFI tests.
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../..', import.meta.url));
const jsBin = path.join(root, 'bin', 'pypurs.js');
const nativeBin = path.join(root, 'bin', 'pypurs-native');

const detectPythons = () => {
  const found = [];
  for (const exe of ['python3.12', 'python3.13']) {
    try {
      execFileSync(exe, ['--version'], { stdio: 'ignore' });
      found.push(exe);
    } catch {
      // skip missing minor version
    }
  }
  if (found.length === 0) found.push('python3');
  return found;
};

const pythons = detectPythons();

const runBin = (bin, args, cwd) => {
  if (bin.endsWith('.js')) {
    return execFileSync('node', [bin, ...args], { cwd, encoding: 'utf8' });
  }
  return execFileSync(bin, args, { cwd, encoding: 'utf8' });
};

test('CLI --version and --help work cleanly', () => {
  const ver = runBin(jsBin, ['--version'], root).trim();
  assert.match(ver, /^pypurs \d+\.\d+\.\d+/);
  const help = runBin(jsBin, ['--help'], root);
  assert.match(help, /--bundle-only/);
  assert.match(help, /--watch/);
});

test('pypurs init scaffolds, compiles, and runs on Python 3.12+ (modular + bundle)', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'pypurs-init-test-'));
  try {
    runBin(jsBin, ['init', 'hello'], dir);
    const projDir = path.join(dir, 'hello');
    runBin(jsBin, ['--main', 'Main', '--bundle', '--quiet'], projDir);

    for (const py of pythons) {
      const modOut = execFileSync(py, ['output/Main/main.py'], { cwd: projDir, encoding: 'utf8' });
      assert.equal(modOut.trim(), 'Hello from pypurs!');
      const bunOut = execFileSync(py, ['output/Main/main.bundle.py'], {
        cwd: projDir,
        encoding: 'utf8',
      });
      assert.equal(bunOut.trim(), 'Hello from pypurs!');
    }
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('ADTs, records, deep TCO (>20000), mutual TCO, keywords, and idiomatic FFI', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'pypurs-core-test-'));
  try {
    fs.mkdirSync(path.join(dir, 'src'), { recursive: true });
    fs.writeFileSync(
      path.join(dir, 'spago.yaml'),
      'package:\n  name: core-test\n  dependencies: []\nworkspace:\n  packageSet:\n    registry: 77.10.1\n',
    );
    fs.writeFileSync(
      path.join(dir, 'src', 'Main.purs'),
      `module Main where

foreign import data Effect :: Type -> Type
foreign import data Unit :: Type

foreign import addInt :: Int -> Int -> Int
foreign import subInt :: Int -> Int -> Int
foreign import mulInt :: Int -> Int -> Int
foreign import eqInt :: Int -> Int -> Boolean
foreign import lteInt :: Int -> Int -> Boolean
foreign import showInt :: Int -> String
foreign import showBool :: Boolean -> String
foreign import appendStr :: String -> String -> String
foreign import printLine :: String -> Effect Unit
foreign import bindEffect :: forall a b. Effect a -> (a -> Effect b) -> Effect b
foreign import from :: String -> String
foreign import list :: Int -> Int

data Maybe a = Nothing | Just a
data Tree = Leaf Int | Branch Tree Tree

sumTo :: Int -> Int -> Int
sumTo n acc =
  if lteInt n 0 then acc
  else sumTo (subInt n 1) (addInt acc n)

isEven :: Int -> Boolean
isEven n = if eqInt n 0 then true else isOdd (subInt n 1)

isOdd :: Int -> Boolean
isOdd n = if eqInt n 0 then false else isEven (subInt n 1)

treeSum :: Tree -> Int
treeSum t = case t of
  Leaf x -> x
  Branch l r -> addInt (treeSum l) (treeSum r)

unwrapOr :: forall a. a -> Maybe a -> a
unwrapOr d m = case m of
  Nothing -> d
  Just x -> x

updateRec :: { x :: Int, label :: String } -> { x :: Int, label :: String }
updateRec r = r { x = addInt r.x 10 }

main :: Effect Unit
main =
  let
    tcoRes = sumTo 25000 0
    evenRes = isEven 12000
    treeRes = treeSum (Branch (Leaf 10) (Branch (Leaf 20) (Leaf 12)))
    m1 = unwrapOr 99 Nothing
    m2 = unwrapOr 99 (Just 7)
    r2 = updateRec { x: 5, label: "ok" }
    kw = from (appendStr "kw:" (showInt (list 41)))
    line1 = appendStr "tco=" (showInt tcoRes)
    line2 = appendStr " even=" (showBool evenRes)
    line3 = appendStr " tree=" (showInt treeRes)
    line4 = appendStr " maybe=" (appendStr (showInt m1) (appendStr "/" (showInt m2)))
    line5 = appendStr " rec=" (appendStr (showInt r2.x) (appendStr ":" r2.label))
    line6 = appendStr " " kw
    all = appendStr line1 (appendStr line2 (appendStr line3 (appendStr line4 (appendStr line5 line6))))
  in
    bindEffect (printLine all) (\\_ -> printLine "emoji:🐍")
`,
    );
    fs.writeFileSync(
      path.join(dir, 'src', 'Main.py'),
      `def addInt(a: int, b: int) -> int:
    return ((a + b + 0x80000000) & 0xFFFFFFFF) - 0x80000000


def subInt(a: int, b: int) -> int:
    return ((a - b + 0x80000000) & 0xFFFFFFFF) - 0x80000000


def mulInt(a: int, b: int) -> int:
    return ((a * b + 0x80000000) & 0xFFFFFFFF) - 0x80000000


def eqInt(a: int, b: int) -> bool:
    return a == b


def lteInt(a: int, b: int) -> bool:
    return a <= b


def showInt(a: int) -> str:
    return str(a)


def showBool(b: bool) -> str:
    return 'true' if b else 'false'


def appendStr(a: str, b: str) -> str:
    return a + b


def printLine(msg: str) -> None:
    print(msg)


def bindEffect(eff, k):
    def _run():
        v = eff()
        return k(v)()

    return _run


@pypurs_export("from")
def from_kw(s: str) -> str:
    return s.upper()


@pypurs_export("list")
def list_builtin(n: int) -> int:
    return n + 1
`,
    );

    // Wait: bindEffect takes a curried callback and returns a thunk; mark it raw or write Effect directly.
    // Let's test pure idiomatic functions AND verify bindEffect works cleanly!
    fs.writeFileSync(
      path.join(dir, 'src', 'Main.py'),
      fs
        .readFileSync(path.join(dir, 'src', 'Main.py'), 'utf8')
        .replace(
          'def bindEffect(eff, k):\n    def _run():\n        v = eff()\n        return k(v)()\n\n    return _run',
          'def bindEffect(eff, k):\n    v = eff()\n    return k(v)()',
        ),
    );

    runBin(jsBin, ['--main', 'Main', '--bundle', '--quiet'], dir);

    const expected = 'tco=312512500 even=true tree=42 maybe=99/7 rec=15:ok KW:42\nemoji:🐍';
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

    if (fs.existsSync(nativeBin)) {
      execFileSync(
        'node',
        [
          path.join(root, 'tools/check/check-output-identity.mjs'),
          'hosts',
          '--js',
          jsBin,
          '--native',
          nativeBin,
          '--project',
          dir,
          '--bundle',
        ],
        { stdio: 'inherit' },
      );
    }
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});
